defmodule GoodBones.VaultCase do
  @moduledoc """
  Tests with whole application nodes in separate VMs. Each test has its own database
  and random keys, so these modules can run at the same time as others.
  """
  use ExUnit.CaseTemplate
  import GoodBones.VaultNode
  alias GoodBones.{Repo, Secrets, VaultNode}

  using do
    quote do
      import GoodBones.VaultCase
      import GoodBones.VaultNode, only: [call: 4, kill: 1, with_repo: 2]
      alias GoodBones.{Repo, Secrets, VaultNode}
      alias GoodBones.Vault.Rotation
      @moduletag :tmp_dir
    end
  end

  setup %{tmp_dir: dir} do
    [a, b, c] =
      for name <- ~w(a b c) do
        path = Path.join(dir, name <> ".key")
        File.write!(path, :crypto.strong_rand_bytes(32))
        path
      end

    db = VaultNode.create_database()
    on_exit(fn -> VaultNode.drop_database(db) end)
    {:ok, a: a, b: b, c: c, db: db}
  end

  ## Nodes

  def up(db, keys) do
    assert {:ok, vm} = boot(db, keys)
    on_exit(fn -> if Process.alive?(vm), do: :peer.stop(vm) end)
    vm
  end

  def restart(vm, db, keys) do
    :peer.stop(vm)
    up(db, keys)
  end

  @doc "Each list of keys must stop a new node at startup."
  def refused(db, key_lists) do
    key_lists
    |> Task.async_stream(&VaultNode.boot(db, &1), max_concurrency: 2, timeout: 30_000)
    |> Enum.each(fn {:ok, result} ->
      assert {:error, reason} = result
      assert reason =~ "vault_"
    end)
  end

  def all_readable(vms, secrets) do
    for vm <- vms, {id, {purpose, bytes}} <- secrets do
      assert {:ok, ^bytes} = call(vm, Secrets, :fetch, [id, purpose])
      # The value stays bound to its purpose.
      assert {:error, :unavailable} = call(vm, Secrets, :fetch, [id, purpose <> "x"])
    end
  end

  ## Records written without a node

  @doc "Register one active key and store `count` secrets under it."
  def seed(db, path, count) do
    with_repo(db, fn _ ->
      {:ok, check} = encrypt("good_bones.vault.check.v1", path)

      Repo.query!("INSERT INTO vault_checks (ciphertext, state) VALUES ($1, 'active')", [check])

      for i <- 1..count, into: %{} do
        bytes = "value-#{i}"
        [id, ciphertext] = envelope(bytes, "p#{i}", path)
        insert(id, ciphertext)
        {Ecto.UUID.load!(id), {"p#{i}", bytes}}
      end
    end)
  end

  def envelope(bytes, purpose, path) do
    id = Ecto.UUID.bingenerate()

    {:ok, ciphertext} =
      encrypt(<<id::binary, byte_size(purpose)::32, purpose::binary, bytes::binary>>, path)

    [id, ciphertext]
  end

  def encrypt(plaintext, path) do
    options = [tag: "GCM.v1." <> key_id(path), key: File.read!(path), iv_length: 12]
    Cloak.Ciphers.AES.GCM.encrypt(plaintext, options)
  end

  def insert(id, ciphertext) do
    Repo.query!(
      "INSERT INTO secrets (id, ciphertext, inserted_at) VALUES ($1, $2, now())",
      [id, ciphertext]
    )
  end

  def key_id(path),
    do:
      :crypto.hash(:sha256, File.read!(path)) |> binary_part(0, 12) |> Base.encode16(case: :lower)

  def ids(ctx), do: %{a: key_id(ctx.a), b: key_id(ctx.b), c: key_id(ctx.c)}

  ## Database state

  def states(ctx) do
    names = Map.new(ids(ctx), fn {name, id} -> {id, name} end)

    with_repo(ctx.db, fn _ ->
      Repo.query!("SELECT key_id, state FROM vault_checks").rows
      |> Map.new(fn [id, state] -> {names[id], state} end)
    end)
  end

  def secrets(db), do: with_repo(db, fn _ -> stored_secrets() end)

  defp stored_secrets,
    do: Map.new(Repo.query!("SELECT id, ciphertext FROM secrets").rows, &List.to_tuple/1)

  def dump(db) do
    with_repo(db, fn _ ->
      %{
        checks:
          Repo.query!("SELECT key_id, ciphertext, state FROM vault_checks ORDER BY key_id").rows,
        secrets: stored_secrets()
      }
    end)
  end

  def wait_for_lock(db), do: wait_until(fn -> lock_waiters(db) > 0 end)

  # Ask on another connection, because the caller has a transaction open.
  def lock_waiters(db) do
    Task.async(fn ->
      Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
        [[count]] =
          Repo.query!(
            "SELECT count(*) FROM pg_stat_activity WHERE datname = $1 AND wait_event_type = 'Lock'",
            [db]
          ).rows

        count
      end)
    end)
    |> Task.await()
  end

  def wait_until(check, tries \\ 200) do
    cond do
      check.() -> :ok
      tries == 0 -> flunk("the expected database state did not appear")
      true -> Process.sleep(20) && wait_until(check, tries - 1)
    end
  end
end
