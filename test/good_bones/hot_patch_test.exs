defmodule GoodBones.HotPatchTest do
  # A patch changes running code for the entire VM.
  use GoodBones.DataCase, async: false
  import GoodBones.AccountFixtures
  import ExUnit.CaptureLog
  alias GoodBones.{Accounts, HotPatch}
  alias GoodBonesWeb.{ErrorHTML, ErrorJSON}

  @json """
  defmodule GoodBonesWeb.ErrorJSON do
    # marker-for-source-redaction
    def detail, do: "Temporary"
    def render(_, _), do: %{errors: %{detail: detail()}}
  end
  """

  @html """
  defmodule GoodBonesWeb.ErrorHTML do
    use GoodBonesWeb, :html
    def render(_, _), do: GoodBonesWeb.ErrorJSON.detail()
  end
  """

  setup do
    {admin, token} = sign_in(user(admin: true))
    original = Enum.map([ErrorHTML, ErrorJSON], &:code.get_object_code/1)
    before = running()

    on_exit(fn ->
      # Test isolation only. The operator has no restore action.
      if running() != before do
        for {module, _, _} <- original, do: assert(:code.soft_purge(module))
        assert :ok = :code.atomic_load(for {m, beam, path} <- original, do: {m, path, beam})
      end

      assert running() == before
    end)

    %{admin: admin, token: token, before: before, original: original}
  end

  test "one paste replaces both modules, allows a new helper and leaves files unchanged",
       %{admin: admin, before: before, original: original} do
    source = @json <> "\n" <> @html
    digest = Base.encode16(:crypto.hash(:sha256, source), case: :lower)
    previous = Logger.level()
    Logger.configure(level: :notice)
    on_exit(fn -> Logger.configure(level: previous) end)

    log =
      capture_log(fn ->
        assert {:ok, {:ok, rows}} = HotPatch.apply(admin, source)
        assert Enum.map(rows, &{&1.node, &1.module}) == [{node(), ErrorHTML}, {node(), ErrorJSON}]

        for row <- rows do
          assert row.outcome == :verified
          assert row.state.kind == :patched
          assert row.state.digest == row.module.module_info(:md5)
        end

        assert ErrorHTML.render("404.html", %{}) == "Temporary"
        assert ErrorJSON.render("404.json", %{}) == %{errors: %{detail: "Temporary"}}
        assert MapSet.new(Keyword.keys(running() -- before)) == MapSet.new([ErrorHTML, ErrorJSON])
        for {m, _, _} = object <- original, do: assert(:code.get_object_code(m) == object)
      end)

    for item <- [admin.id, digest, "verified", "ErrorHTML", "ErrorJSON"], do: assert(log =~ item)
    refute log =~ "marker-for-source-redaction"
    refute log =~ "def detail"
    refute log =~ admin.email
  end

  test "a missing export in the second module blocks the entire set", %{
    admin: admin,
    before: before
  } do
    source = @json <> String.replace(@html, "def render", "def renamed")
    assert {:ok, {:blocked, rows}} = HotPatch.apply(admin, source)

    assert %{ErrorHTML => :missing_functions, ErrorJSON => :skipped} =
             Map.new(rows, &{&1.module, &1.outcome})

    assert Enum.all?(rows, &(&1.state.kind == :release))
    assert running() == before
  end

  test "unchanged application files can use Phoenix and Ecto macros", %{admin: admin} do
    files = ~w(
      lib/good_bones_web.ex
      lib/good_bones/schema.ex
      lib/good_bones/accounts/event.ex
      lib/good_bones_web/components/core_components.ex
      lib/good_bones_web/components/layouts.ex
      lib/good_bones_web/controllers/session_controller.ex
      lib/good_bones_web/live/knob_live.ex
    )

    source = Enum.map_join(files, "\n", &File.read!/1)
    assert {:ok, {:ok, rows}} = HotPatch.apply(admin, source)
    modules = Enum.map(rows, & &1.module)

    on_exit(fn ->
      for module <- modules, do: assert(:code.soft_purge(module))
      assert :ok = :code.atomic_load(modules)
    end)

    assert length(rows) == length(files)
    assert Enum.all?(rows, &(&1.outcome == :verified))
  end

  test "a temporary module can be added and replaced without any file", %{admin: admin} do
    module = TemporaryGreeting

    source = """
    defmodule TemporaryGreeting do
      def message, do: "Hello"
    end
    """

    assert :code.which(module) == :non_existing

    on_exit(fn ->
      assert :code.soft_purge(module)
      :code.delete(module)
      assert :code.soft_purge(module)
    end)

    for value <- ["Hello", "Welcome"] do
      assert {:ok, {:ok, [row]}} = HotPatch.apply(admin, String.replace(source, "Hello", value))
      assert row.module == module and row.node == node()
      assert row.outcome == :verified and row.state.kind == :temporary
      assert row.state.digest == module.module_info(:md5)
      assert apply(module, :message, []) == value
      assert :code.get_object_code(module) == :error
    end
  end

  test "rejects the whole paste for invalid definitions or compilation failures",
       %{admin: admin, before: before} do
    for {suffix, error} <- [
          {"defmodule GoodBonesWeb.ErrorHTML do", :syntax},
          {"1 + 1", :definitions},
          {"defmodule GoodBonesWeb.ErrorHTML do\n defmodule Inner do\n end\nend", :definitions},
          {"defmodule Enum do\nend", :protected_module},
          {"defmodule GoodBones.HotPatch do\nend", :protected_module},
          {"defmodule GoodBonesWeb.ErrorHTML do\n @on_load :init\n end", :definitions},
          {"defmodule GoodBonesWeb.ErrorHTML do\n send(self(), :bad)\n end", :compile_context},
          {@json, :duplicate},
          {String.replace(@html, "GoodBonesWeb.ErrorJSON.detail()", "missing()"), :compile},
          {String.replace(@html, "GoodBonesWeb.ErrorJSON.detail()", "unused = 1"), :warnings}
        ] do
      assert {:error, reason} = HotPatch.apply(admin, @json <> suffix)
      assert reason == error or match?({^error, _}, reason)
      assert running() == before
    end
  end

  test "module attributes can compute values without reading the running app's state" do
    source = """
    defmodule ExampleLookup do
      @lookup Map.new([one: 1])
      def value, do: @lookup
      def current(key), do: Application.get_env(:good_bones, key)
    end
    """

    assert {:ok, %{ExampleLookup => _}} = HotPatch.Compiler.build(source, [])

    for read <- [
          "Application.compile_env(:good_bones, :local_routes, false)",
          "Application.get_env(:good_bones, :local_routes, false)",
          "Mix.env()",
          ":persistent_term.get(:lookup, %{})"
        ] do
      assert {:error, :compile_context} =
               HotPatch.Compiler.build(String.replace(source, "Map.new([one: 1])", read), [])
    end
  end

  test "rejects bad input before compiling", %{admin: admin} do
    for input <- [" ", String.duplicate("x", 65_537), <<255>>, nil] do
      assert {:error, :source} = HotPatch.apply(admin, input)
    end
  end

  test "only a current admin session can apply", %{admin: admin, token: token, before: before} do
    {other, _} = sign_in(user())

    for actor <- [nil, other, %{other | admin: true}, %{admin | impersonated_by: other}] do
      assert {:error, :forbidden} = HotPatch.apply(actor, @json)
    end

    Accounts.revoke_session(token)
    assert {:error, :forbidden} = HotPatch.apply(admin, @json)
    assert running() == before
  end

  test "a process running old code survives and blocks a whole set", %{admin: admin} do
    waiting = """
    defmodule GoodBonesWeb.ErrorJSON do
      def render(pid, _) do
        send(pid, :waiting)
        receive do
          :stop -> :ok
        end
      end
    end
    """

    assert {:ok, {:ok, _}} = HotPatch.apply(admin, waiting)
    {pid, ref} = spawn_monitor(ErrorJSON, :render, [self(), %{}])

    try do
      assert_receive :waiting
      assert {:ok, {:ok, [first]}} = HotPatch.apply(admin, @json)
      assert first.state.old_processes
      assert {:ok, {:blocked, rows}} = HotPatch.apply(admin, @json <> @html)

      assert %{ErrorJSON => :busy, ErrorHTML => :skipped} =
               Map.new(rows, &{&1.module, &1.outcome})

      assert ErrorHTML.render("404.html", %{}) == "Not Found"
      assert Process.alive?(pid)
    after
      send(pid, :stop)
      assert_receive {:DOWN, ^ref, _, _, :normal}
    end

    assert {:ok, {:ok, _}} = HotPatch.apply(admin, @json <> @html)
  end

  defp running do
    {:ok, modules} = :application.get_key(:good_bones, :modules)
    for module <- modules, do: {module, module.module_info(:md5)}
  end
end
