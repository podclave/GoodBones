defmodule GoodBones.Vault.Rotation do
  @moduledoc """
  Trusted operator console only. Move stored secrets to this node's write key, then
  retire the old key. Nothing here runs by itself. See
  `docs/settings-and-secrets.md` for the deployment steps.
  """

  import Ecto.Query, only: [from: 2]
  alias GoodBones.{Repo, Vault}

  @max_batch 1_000

  @doc """
  Report this node's key identifiers, the state of each known key and the number of
  secrets that do not use this node's write key. Contains no key or secret bytes.
  """
  def status do
    ids = Vault.key_ids()

    keys =
      Repo.query!("SELECT key_id, state FROM vault_checks").rows
      |> Map.new(fn [id, state] -> {id, state} end)

    Map.merge(ids, %{keys: keys, remaining: remaining(ids.write)})
  end

  @doc """
  Re-encrypt at most `limit` secrets in one transaction and return the count. Repeat
  until it returns `{:ok, 0}`. An interrupted call changes nothing. A damaged row
  stops the call and returns its ID.
  """
  def reencrypt(limit \\ 100) when limit in 1..@max_batch do
    write = Vault.key_ids().write

    transact(fn ->
      # Skip a row that another call holds. A later call finds it again.
      rows =
        Repo.query!(
          """
          SELECT id, ciphertext FROM secrets
          WHERE good_bones_vault_key_id(ciphertext) IS DISTINCT FROM $1
          ORDER BY id LIMIT $2 FOR UPDATE SKIP LOCKED
          """,
          [write, limit],
          log: false
        ).rows

      Enum.each(rows, fn [id, old] ->
        # The plaintext holds the ID and purpose. Carry it over unchanged.
        plaintext = open(id, old) || Repo.rollback({:unreadable, Ecto.UUID.load!(id)})

        Repo.query!(
          "UPDATE secrets SET ciphertext = $2 WHERE id = $1",
          [id, Vault.encrypt!(plaintext)],
          log: false
        )
      end)

      {:ok, length(rows)}
    end)
  end

  @doc """
  Permanently refuse writes with `old_key`, after proof that every stored secret opens
  with this node's write key. Get the identifier from `status/0`.
  """
  def retire(old_key) when is_binary(old_key) do
    write = Vault.key_ids().write

    transact(fn ->
      Vault.lock_keys!()

      # Wait for open writes with the old key. Later writes wait here, then fail.
      old =
        Repo.query!(
          "SELECT 1 FROM vault_checks WHERE key_id = $1 AND state <> 'retired' FOR UPDATE",
          [old_key]
        )

      active =
        Repo.query!("SELECT 1 FROM vault_checks WHERE key_id = $1 AND state = 'active'", [write])

      cond do
        old_key == write -> {:error, :key_in_use}
        active.num_rows == 0 -> {:error, :write_key_not_active}
        old.num_rows == 0 -> {:error, :unknown_key}
        true -> prove_and_retire(old_key, write)
      end
    end)
  end

  defp prove_and_retire(old_key, write) do
    case remaining(write) do
      0 ->
        from(s in "secrets", select: {s.id, s.ciphertext})
        |> Repo.stream(log: false)
        |> Enum.each(fn {id, bytes} ->
          open(id, bytes) || Repo.rollback({:unreadable, Ecto.UUID.load!(id)})
        end)

        Repo.query!("UPDATE vault_checks SET state = 'retired' WHERE key_id = $1", [old_key])
        {:ok, :retired}

      count ->
        {:error, {:remaining, count}}
    end
  end

  defp remaining(write) do
    [[count]] =
      Repo.query!(
        """
        SELECT count(*) FROM secrets
        WHERE good_bones_vault_key_id(ciphertext) IS DISTINCT FROM $1
        """,
        [write],
        log: false
      ).rows

    count
  end

  # Same envelope as GoodBones.Secrets, without a known purpose.
  defp open(id, bytes) do
    case Vault.decrypt(bytes) do
      {:ok, <<^id::binary-size(16), size::32, _::binary-size(size), _, _::binary>> = plaintext} ->
        plaintext

      _ ->
        nil
    end
  rescue
    _ in [MatchError, ArgumentError, FunctionClauseError] -> nil
  end

  # An outer transaction could hold locks between batches or hide newer writes.
  defp transact(fun) do
    if Repo.in_transaction?(), do: {:error, :nested_transaction}, else: Repo.transact(fun)
  end
end
