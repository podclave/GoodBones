defmodule GoodBones.HotPatch.Compiler do
  @moduledoc false

  # Elixir loads a module as it compiles it. Compile in a short-lived,
  # unconnected VM and return only the validated module names and binaries.
  # Compilation itself requires deployment authority.
  def build(source, replaceable) do
    paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
    args = [~c"+S", ~c"2", ~c"-kernel", ~c"logger_level", ~c"none"] ++ boot() ++ paths

    erl =
      Path.join([to_string(:code.root_dir()), "erts-#{:erlang.system_info(:version)}", "bin/erl"])

    {:ok, peer, _} =
      :peer.start(%{
        connection: :standard_io,
        exec: String.to_charlist(erl),
        args: args,
        env: [{~c"ERL_CRASH_DUMP", ~c"/dev/null"}],
        wait_boot: 5_000
      })

    try do
      {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
      :peer.call(peer, __MODULE__, :compile_modules, [source, replaceable], 10_000)
    after
      :peer.stop(peer)
    end
  catch
    _, _ -> {:error, :compiler_unavailable}
  end

  defp boot do
    case System.get_env("RELEASE_VSN") do
      nil ->
        []

      vsn ->
        root = to_string(:code.root_dir())
        start = Path.join([root, "releases", vsn, "start_clean"])

        [
          ~c"-boot",
          to_charlist(start),
          ~c"-boot_var",
          ~c"RELEASE_LIB",
          to_charlist(Path.join(root, "lib"))
        ]
    end
  end

  # Run this on the compiler VM only. Never send a diagnostic, exception
  # or source excerpt back to a logger or to the caller.
  def compile_modules(source, replaceable) do
    {:ok, sink} = StringIO.open("")
    Process.group_leader(self(), sink)

    Code.compiler_options(
      ignore_module_conflict: true,
      debug_info: false,
      docs: false,
      tracers: [__MODULE__]
    )

    with {:ok, ast} <- Code.string_to_quoted(source, emit_warnings: false),
         {:ok, modules} <- targets(ast, replaceable),
         {compiled, diagnostics} <-
           Code.with_diagnostics(fn -> Code.compile_quoted(ast, "hot_patch") end),
         true <- Enum.sort(Keyword.keys(compiled)) == Enum.sort(modules),
         [] <- diagnostics do
      {:ok, Map.new(compiled)}
    else
      {:error, {location, _, _}} -> {:error, {:syntax, location[:line]}}
      {:error, reason} -> {:error, reason}
      [_ | _] -> {:error, :warnings}
      false -> {:error, :generated_modules}
    end
  rescue
    error in [CompileError, SyntaxError] -> {:error, {:compile, error.line}}
    _ -> {:error, :compile}
  catch
    :throw, :compile_context -> {:error, :compile_context}
    _, _ -> {:error, :compile}
  end

  # The compiler VM has the release files but not the original build or app
  # state. Check resolved calls, including those emitted by macros. Calls in
  # ordinary function bodies will run on the application node.
  @doc false
  def trace({:compile_env, _, _, _}, _), do: throw(:compile_context)

  def trace({kind, _, mod, fun, _}, %{function: nil})
      when kind in [:remote_function, :imported_function] and
             (mod in [
                Mix,
                Application,
                System,
                Process,
                :application,
                :os,
                :ets,
                :persistent_term
              ] or
                (mod in [Kernel, :erlang] and fun in [:self, :send])),
      do: throw(:compile_context)

  def trace(_, _), do: :ok

  # Check every definition before compiling any of them. Also check the
  # compiler's output above, since macros can generate additional modules.
  defp targets(ast, replaceable) do
    forms =
      case ast do
        {:__block__, _, forms} -> forms
        form -> [form]
      end

    names = Enum.map(forms, &target/1)

    cond do
      names == [] or nil in names ->
        {:error, :definitions}

      names != Enum.uniq(names) ->
        {:error, :duplicate}

      Enum.any?(names, &(&1 not in replaceable and :code.which(&1) != :non_existing)) ->
        {:error, :protected_module}

      true ->
        {:ok, names}
    end
  end

  defp target({:defmodule, _, [{:__aliases__, _, parts}, [do: body]]}) do
    if Enum.all?(parts, &is_atom/1) and not nested_or_on_load?(body),
      do: Module.concat(parts)
  end

  defp target(_), do: nil

  defp nested_or_on_load?(body) do
    {_, found} =
      Macro.prewalk(body, false, fn
        {name, _, _} = ast, _ when name in [:defmodule, :defimpl, :defprotocol] -> {ast, true}
        {:@, _, [{:on_load, _, _}]} = ast, _ -> {ast, true}
        ast, found -> {ast, found}
      end)

    found
  end
end
