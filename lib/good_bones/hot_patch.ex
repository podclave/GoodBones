defmodule GoodBones.HotPatch do
  @moduledoc """
  Add temporary modules and replace application modules in memory. Admins have deployment
  authority. Compilation itself can run code with the app's privileges.
  """
  require Logger
  alias GoodBones.{Accounts, Repo}
  alias GoodBones.HotPatch.Compiler

  def targets, do: Enum.sort([node() | Node.list()])

  def apply(%{admin: true, impersonated_by: nil} = user, source) do
    Repo.transact(
      fn ->
        with true <- Accounts.admin?(user, lock: true),
             :ok <- validate(source),
             :ok <- lock() do
          nodes = targets()
          digest = Base.encode16(:crypto.hash(:sha256, source), case: :lower)
          audit = "Hot patch actor=#{user.id} source_sha256=#{digest}"
          Logger.notice("#{audit} requested")

          case Compiler.build(source, replaceable_modules()) do
            {:ok, beams} ->
              {status, rows} = distribute(nodes, beams)
              outcomes = Enum.map(rows, &{&1.node, &1.module, &1.outcome})
              Logger.notice("#{audit} #{status} #{inspect(outcomes, limit: :infinity)}")
              {:ok, {status, rows}}

            {:error, reason} = error ->
              Logger.notice("#{audit} rejected #{inspect(reason)}")
              error
          end
        else
          false -> {:error, :forbidden}
          error -> error
        end
      end,
      timeout: 45_000
    )
  end

  def apply(_, _), do: {:error, :forbidden}

  defp validate(source) do
    if is_binary(source) and byte_size(source) in 1..65_536 and String.valid?(source) and
         String.trim(source) != "",
       do: :ok,
       else: {:error, :source}
  end

  # Serialize admins on different nodes. A database rollback cannot undo a load.
  defp lock do
    [[locked]] =
      Repo.query!("SELECT pg_try_advisory_xact_lock(hashtextextended('good_bones:hot_patch', 0))").rows

    if locked, do: :ok, else: {:error, :in_progress}
  end

  defp replaceable_modules do
    {:ok, modules} = :application.get_key(:good_bones, :modules)

    for module <- modules,
        module == GoodBonesWeb or
          String.starts_with?(Atom.to_string(module), [
            "Elixir.GoodBones.",
            "Elixir.GoodBonesWeb."
          ]),
        module not in [__MODULE__, Compiler, GoodBonesWeb.HotPatchLive],
        do: module
  end

  defp distribute(nodes, beams) do
    modules = Map.keys(beams) |> Enum.sort()
    before = each(nodes, fn -> probe(modules) end)
    local = before[node()]

    # The dev reloader can remove a file while the VM still lists its module.
    # Require a complete snapshot, including on the coordinating node.
    incompatible =
      if is_map(local) do
        for {m, beam} <- beams,
            local.modules[m].kind in [:release, :patched],
            exports(original(m)) -- exports(beam) != [],
            do: m
      else
        []
      end

    # If one check fails, the rest of the set is skipped on every node.
    checks =
      for name <- nodes, module <- modules do
        state = before[name]

        outcome =
          cond do
            not is_map(state) -> state
            not is_map(local) -> :skipped
            state.release != local.release -> :different_release
            state.modules[module].kind == :occupied -> :name_in_use
            module in incompatible -> :missing_functions
            state.modules[module].old_processes -> :busy
            true -> :skipped
          end

        row(name, module, state, outcome)
      end

    if Enum.all?(checks, &(&1.outcome == :skipped)) do
      load_and_verify(nodes, modules, beams, before)
    else
      {:blocked, checks}
    end
  end

  defp load_and_verify(nodes, modules, beams, before) do
    attempts = each(nodes, fn -> install(beams, before[node()]) end)
    after_load = each(nodes, fn -> probe(modules) end)

    rows =
      for name <- nodes, module <- modules do
        state = after_load[name]
        attempt = attempts[name]

        outcome =
          cond do
            not is_map(state) or attempt == :unknown -> :unknown
            attempt != :ok -> Map.get(attempt, module, :skipped)
            state.boot != before[name].boot -> :changed
            state.modules[module].digest != md5(beams[module]) -> :changed
            true -> :verified
          end

        row(name, module, state, outcome)
      end

    status = if Enum.all?(rows, &(&1.outcome == :verified)), do: :ok, else: :partial
    {status, rows}
  end

  defp row(name, module, state, outcome) do
    running = if is_map(state), do: state.modules[module], else: :unknown
    %{node: name, module: module, state: running, outcome: outcome}
  end

  defp each(nodes, fun) do
    Enum.zip_with(nodes, :erpc.multicall(nodes, fun, 5_000), fn
      name, {:ok, result} -> {name, result}
      name, _ -> {name, :unknown}
    end)
    |> Map.new()
  end

  # Recheck the target just before loading. A module that is already current
  # needs no swap. Soft purge checks executing code, not stored functions.
  defp install(beams, expected) do
    modules = Map.keys(beams)

    if probe(modules) == expected do
      changes =
        for {module, beam} <- beams,
            expected.modules[module].digest != md5(beam),
            do: {module, ~c"hot_patch", beam}

      load(changes)
    else
      Map.new(modules, &{&1, :changed})
    end
  end

  defp load([]), do: :ok

  defp load(changes) do
    busy = for {m, _, _} <- changes, not :code.soft_purge(m), into: %{}, do: {m, :busy}

    if busy == %{} do
      case :code.atomic_load(changes) do
        :ok -> :ok
        {:error, errors} -> Map.new(errors, fn {m, _} -> {m, :load_failed} end)
      end
    else
      busy
    end
  end

  defp probe(modules) do
    replaceable = replaceable_modules()

    %{
      boot: {System.pid(), :erlang.system_info(:creation)},
      release: release(),
      modules: Map.new(modules, &{&1, running(&1, replaceable)})
    }
  catch
    :incomplete_build -> :incomplete_build
  end

  # A new module has no release file. Check for a name collision on each
  # node, including code loaded only in memory outside the patch tool.
  defp running(module, replaceable) do
    if module in replaceable do
      digest = module.module_info(:md5)
      kind = if digest == md5(original(module)), do: :release, else: :patched
      loaded(module, kind, digest)
    else
      case :code.which(module) do
        :non_existing -> %{kind: :absent, digest: nil, old_processes: false}
        ~c"hot_patch" -> loaded(module, :temporary, module.module_info(:md5))
        _ -> %{kind: :occupied, digest: nil, old_processes: false}
      end
    end
  end

  defp loaded(module, kind, digest) do
    %{
      digest: digest,
      kind: kind,
      old_processes:
        :erlang.check_old_code(module) and
          Enum.any?(Process.list(), &:erlang.check_process_code(&1, module))
    }
  end

  # Compare the original files even when a running module already has a patch.
  defp release do
    {:ok, modules} = :application.get_key(:good_bones, :modules)
    files = for m <- Enum.sort(modules), do: md5(original(m))
    :crypto.hash(:sha256, :erlang.term_to_binary({System.version(), System.otp_release(), files}))
  end

  defp original(module) do
    case :code.get_object_code(module) do
      {^module, beam, _} -> beam
      :error -> throw(:incomplete_build)
    end
  end

  defp exports(beam) do
    {:ok, {_, [exports: exports]}} = :beam_lib.chunks(beam, [:exports])
    exports
  end

  defp md5(beam) do
    {:ok, {_, md5}} = :beam_lib.md5(beam)
    md5
  end
end
