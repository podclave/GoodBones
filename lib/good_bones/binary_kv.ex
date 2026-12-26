defmodule GoodBones.BinaryKV do
  @moduledoc """
  Small, trusted Erlang terms under shared text keys in Postgres.

  Keys are 1–1024 bytes of UTF-8 without NUL. A write replaces the entire
  entry. Pass `ttl: seconds` for a deadline or omit it for no expiry.
  Postgres checks the deadline at the start of each statement. Cleanup
  only reclaims space. This is neither a secret store nor a parser for
  untrusted bytes. Use string keys for dynamic names. Atoms must already
  exist in the reading VM. PIDs and references cannot restore live resources.
  """

  alias GoodBones.Repo

  @max_bytes 1_048_576

  @type options :: [ttl: pos_integer()]

  @spec get(String.t()) :: term()
  def get(key) do
    case fetch(key) do
      {:ok, value} -> value
      :error -> nil
    end
  end

  @doc "Distinguish a stored nil from a missing or expired key."
  @spec fetch(String.t()) :: {:ok, term()} | :error
  def fetch(key) do
    sql = """
    SELECT CASE WHEN octet_length(value) <= $2 THEN value END
    FROM binary_kv
    WHERE key = $1 AND (expires_at IS NULL OR expires_at > statement_timestamp())
    """

    case Repo.query!(sql, [key!(key), @max_bytes], log: false).rows do
      [] -> :error
      [[nil]] -> too_large!()
      [[bytes]] -> {:ok, decode!(bytes)}
    end
  end

  @upsert """
  INSERT INTO binary_kv (key, value, expires_at)
  VALUES ($1, $2, statement_timestamp() + make_interval(secs => $3::integer))
  ON CONFLICT (key) DO UPDATE
  SET value = excluded.value, expires_at = excluded.expires_at
  """

  @spec put(String.t(), term(), options()) :: :ok
  def put(key, value, opts \\ []) do
    write(@upsert, key, value, opts)
    :ok
  end

  @doc "Claim a missing or expired key atomically. A failed claim leaves the entry intact."
  @spec put_new(String.t(), term(), options()) :: boolean()
  def put_new(key, value, opts \\ []) do
    sql = @upsert <> "WHERE binary_kv.expires_at <= statement_timestamp()"
    write(sql, key, value, opts).num_rows == 1
  end

  @spec delete(String.t()) :: :ok
  def delete(key) do
    Repo.query!("DELETE FROM binary_kv WHERE key = $1", [key!(key)], log: false)
    :ok
  end

  @doc "Remove one batch, skipping rows locked by other writers or sweepers."
  @spec delete_expired(pos_integer()) :: non_neg_integer()
  def delete_expired(limit) when is_integer(limit) and limit > 0 do
    sql = """
    WITH batch AS MATERIALIZED (
      SELECT key FROM binary_kv
      WHERE expires_at <= statement_timestamp()
      ORDER BY expires_at
      LIMIT $1
      FOR UPDATE SKIP LOCKED
    )
    DELETE FROM binary_kv WHERE key IN (SELECT key FROM batch)
    """

    Repo.query!(sql, [limit], log: false).num_rows
  end

  defp write(sql, key, value, opts) do
    if :erlang.external_size(value) > @max_bytes, do: too_large!()
    bytes = :erlang.term_to_binary(value)
    # Reject unreadable terms before replacing a valid entry.
    decode!(bytes)
    Repo.query!(sql, [key!(key), bytes, ttl!(opts)], log: false)
  end

  defp too_large!, do: raise(ArgumentError, "BinaryKV value exceeds 1 MiB")

  # The writer never compresses. Do not inflate unexpected stored data.
  defp decode!(<<131, 80, _::binary>>), do: raise(ArgumentError, "compressed term")

  defp decode!(bytes) do
    {value, used} = Plug.Crypto.non_executable_binary_to_term(bytes, [:safe, :used])
    if used != byte_size(bytes), do: raise(ArgumentError)
    value
  rescue
    ArgumentError -> raise ArgumentError, "invalid BinaryKV term or atom unavailable on this VM"
  end

  defp key!(key) do
    if is_binary(key) and byte_size(key) in 1..1024 and String.valid?(key) and
         not String.contains?(key, <<0>>) do
      key
    else
      raise ArgumentError, "expected a UTF-8 key of 1–1024 bytes without NUL"
    end
  end

  defp ttl!([]), do: nil
  defp ttl!(ttl: seconds) when seconds in 1..2_147_483_647, do: seconds
  defp ttl!(_), do: raise(ArgumentError, "expected ttl in whole seconds from 1 to 2147483647")
end
