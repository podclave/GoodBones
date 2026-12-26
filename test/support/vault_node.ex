defmodule GoodBones.VaultNode do
  @moduledoc "Run the application in separate VMs against one temporary database."
  alias GoodBones.{Accounts, Knob, Repo, Secrets}

  @pool [pool: DBConnection.ConnectionPool, pool_size: 4, log: false]

  @doc "Create a database with all migrations and return its name."
  def create_database(opts \\ [all: true]) do
    name = "good_bones_rotation_#{System.unique_integer([:positive])}_#{System.os_time()}"
    :ok = Repo.__adapter__().storage_up(repo_config(name))
    migrate(name, opts)
    name
  end

  def drop_database(name),
    do: Repo.__adapter__().storage_down([force_drop: true] ++ repo_config(name))

  def migrate(name, opts \\ [all: true], direction \\ :up) do
    with_repo(name, fn pid ->
      Ecto.Migrator.run(Repo, migrations(), direction, [dynamic_repo: pid, log: false] ++ opts)
    end)
  end

  # `mix test` has already loaded these modules once. Compile them once more only.
  defp migrations do
    :global.trans({__MODULE__, self()}, fn ->
      :persistent_term.get(__MODULE__, nil) || load_migrations()
    end)
  end

  defp load_migrations do
    old = Code.get_compiler_option(:ignore_module_conflict)
    Code.put_compiler_option(:ignore_module_conflict, true)

    loaded =
      for file <- Path.wildcard(Ecto.Migrator.migrations_path(Repo) <> "/*.exs") do
        [{module, _}] = Code.compile_file(file)
        {file |> Path.basename() |> Integer.parse() |> elem(0), module}
      end

    Code.put_compiler_option(:ignore_module_conflict, old)
    :persistent_term.put(__MODULE__, loaded)
    loaded
  end

  @doc "Run queries from the test VM without the SQL sandbox."
  def with_repo(name, fun) do
    {:ok, pid} = Repo.start_link([name: nil] ++ repo_config(name))
    old = Repo.put_dynamic_repo(pid)

    try do
      fun.(pid)
    after
      Repo.put_dynamic_repo(old)
      Supervisor.stop(pid)
    end
  end

  defp repo_config(name), do: Keyword.merge(Repo.config(), [database: name] ++ @pool)

  @doc "Start one VM. Its first key writes. The optional second key only reads."
  def boot(database, keys) do
    paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
    args = [~c"-kernel", ~c"logger_level", ~c"none" | paths]
    {:ok, vm, _} = :peer.start(%{connection: :standard_io, args: args})

    env =
      for app <- [:good_bones, :oban, :phoenix, :phoenix_live_view, :swoosh],
          do: {app, Application.get_all_env(app)}

    case call(vm, __MODULE__, :start_app, [env, database, keys]) do
      :ok ->
        {:ok, vm}

      error ->
        :peer.stop(vm)
        error
    end
  end

  def start_app(env, database, keys) do
    # Loading an application would otherwise discard values that are already set.
    put = fn app, key, value -> Application.put_env(app, key, value, persistent: true) end
    for {app, values} <- env, {key, value} <- values, do: put.(app, key, value)
    put.(:logger, :level, :none)
    [write | read] = keys
    vault = [bootstrap: {:file, write}] ++ Enum.map(read, &{:read_key, &1})
    put.(:good_bones, GoodBones.Vault, vault)
    put.(:good_bones, GoodBones.Repo, repo_config(database))
    put.(:good_bones, :knob_cache, true)

    case Application.ensure_all_started(:good_bones) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  def call(vm, module, function, args), do: :peer.call(vm, module, function, args, 20_000)

  @doc "End the VM without an orderly shutdown."
  def kill(vm) do
    ref = Process.monitor(vm)
    :peer.cast(vm, :erlang, :halt, [137, [flush: false]])
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
  end

  ## Called inside a VM

  def set_knob(actor, value), do: Knob.set(:sweep_seconds, value, actor: actor)

  def read_knob do
    :ok = Knob.Cache.reconcile()
    Knob.get(:sweep_seconds)
  end

  def actor do
    {:ok, user} = Accounts.create_user("admin@example.invalid", admin: true)
    token = Ecto.UUID.generate()

    Repo.query!(
      "INSERT INTO user_sessions (user_id, token_hash, expires_at) VALUES ($1,$2,now() + interval '1 hour')",
      [Ecto.UUID.dump!(user.id), :crypto.hash(:sha256, token)]
    )

    Accounts.current_user(token)
  end

  @doc "Store one secret, or return the database's reason for refusal."
  def create(bytes, purpose) do
    Secrets.create!(bytes, purpose)
  rescue
    error in Postgrex.Error -> {:refused, error.postgres.code}
  end
end
