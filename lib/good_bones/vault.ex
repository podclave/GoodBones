defmodule GoodBones.Vault do
  @moduledoc """
  Authenticate the keys against this database before publishing them to Cloak.

  `:bootstrap` names the key that writes. An optional `:read_key` file names one
  more key that can only decrypt, for use during a rotation. Cloak selects the key
  from the tag on each value. See `GoodBones.Vault.Rotation`.
  """
  use Cloak.Vault, otp_app: :good_bones

  alias GoodBones.Repo

  @check "good_bones.vault.check.v1"

  @impl true
  def init(opts) do
    other = Keyword.get(opts, :read_key)

    case Keyword.get(opts, :bootstrap) do
      :ephemeral when is_nil(other) -> ephemeral()
      {:local, path} when is_binary(path) -> bootstrap(path, true, other)
      {:file, path} when is_binary(path) -> bootstrap(path, false, other)
      _ -> {:stop, :invalid_vault_source}
    end
  end

  @doc "Public identifiers of the write key and the optional read key on this node."
  def key_ids, do: GenServer.call(__MODULE__, :key_ids)

  @doc false
  def lock_keys! do
    # Serializes starts, retirement and first registration, including across hosts.
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended('vault:keys', 0))")
  end

  if Mix.env() == :test do
    defp ephemeral do
      key = :crypto.strong_rand_bytes(32)
      {:ok, config(key, nil)}
    end
  else
    defp ephemeral, do: {:stop, :ephemeral_vault_requires_test_build}
  end

  @impl true
  def handle_call(:save_config = message, from, state), do: super(message, from, state)
  def handle_call(:key_ids, _, state), do: {:reply, state[:key_ids], state}
  def handle_call(_, _, state), do: {:reply, {:error, :unsupported}, state}

  @impl true
  def format_status(status), do: Map.put(status, :state, :redacted)

  defp bootstrap(path, create?, other) do
    with {:ok, write} <- read_write_key(path, create?),
         {:ok, read} <- read_other_key(other, write),
         {:ok, config} <- Repo.transact(fn -> register(write, read) end) do
      {:ok, config}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  defp read_write_key(path, create?) do
    case read_key(path, create?) do
      {:ok, key} when byte_size(key) == 32 -> {:ok, key}
      _ -> {:error, :vault_key_file_missing_or_invalid}
    end
  end

  defp read_other_key(nil, _), do: {:ok, nil}

  defp read_other_key(path, write) when is_binary(path) do
    case File.read(path) do
      {:ok, key} when byte_size(key) == 32 and key != write -> {:ok, key}
      _ -> {:error, :vault_read_key_file_missing_or_invalid}
    end
  end

  defp read_other_key(_, _), do: {:error, :vault_read_key_file_missing_or_invalid}

  # Cloak encrypts with the first cipher and decrypts with the one that has the tag.
  defp config(write, read) do
    cipher = fn key ->
      {Cloak.Ciphers.AES.GCM, tag: "GCM.v1." <> key_id(key), key: key, iv_length: 12}
    end

    [
      ciphers: [default: cipher.(write)] ++ if(read, do: [read: cipher.(read)], else: []),
      key_ids: %{write: key_id(write), read: read && key_id(read)}
    ]
  end

  defp key_id(key),
    do: :crypto.hash(:sha256, key) |> binary_part(0, 12) |> Base.encode16(case: :lower)

  defp register(write, read) do
    lock_keys!()

    rows =
      Repo.query!("SELECT key_id, state, ciphertext FROM vault_checks", [], log: false).rows

    config = config(write, read)

    if admit(rows, config, config[:key_ids]),
      do: {:ok, config},
      else: {:error, :vault_key_does_not_match_database}
  end

  # The first start registers its keys. Secrets without a check row are a damaged
  # database, because the trigger on the table refuses them.
  defp admit([], config, %{read: read}) do
    if Repo.exists?("secrets") do
      false
    else
      add_check(config, :default, "active")
      if read, do: add_check(config, :read, "staged")
      true
    end
  end

  defp admit(rows, config, %{write: write, read: read}) do
    states = Map.new(rows, fn [id, state, _] -> {id, state} end)
    in_use = for [id, state, _] <- rows, state != "retired", do: id

    # A key with stored values must be readable here, and each known key must
    # open its own check. A retired key can never write again.
    readable? =
      Enum.all?(rows, fn [id, state, check] ->
        if id in [write, read],
          do: decrypt(config, check) == {:ok, @check},
          else: state != "active"
      end)

    cond do
      not readable? ->
        false

      states[write] == "active" and (is_nil(read) or is_map_key(states, read)) ->
        true

      # Announce the next key while every node still writes with the current one.
      states[write] == "active" and in_use == [write] ->
        add_check(config, :read, "staged")
        true

      # The flip. The previous key stays active and readable until retirement.
      states[write] == "staged" ->
        Repo.query!("UPDATE vault_checks SET state = 'active' WHERE key_id = $1", [write])
        true

      true ->
        false
    end
  end

  defp add_check(config, label, state) do
    Repo.query!(
      "INSERT INTO vault_checks (ciphertext, state) VALUES ($1, $2)",
      [Cloak.Vault.encrypt!(config, @check, label), state],
      log: false
    )
  end

  defp decrypt(config, bytes) do
    Cloak.Vault.decrypt(config, bytes)
  rescue
    _ in [MatchError, ArgumentError, FunctionClauseError] -> :error
  end

  defp read_key(path, create?) do
    case File.read(path) do
      {:error, :enoent} when create? ->
        if Repo.exists?("vault_checks") or Repo.exists?("secrets") do
          {:error, :missing_key}
        else
          create_local_key(path)
        end

      result ->
        result
    end
  end

  defp create_local_key(path) do
    temp = path <> "." <> Ecto.UUID.generate()

    try do
      File.open!(temp, [:write, :binary, :exclusive], fn file ->
        File.chmod!(temp, 0o600)
        :ok = IO.binwrite(file, :crypto.strong_rand_bytes(32))
        :ok = :file.sync(file)
      end)

      case File.ln(temp, path) do
        :ok -> File.read(path)
        {:error, :eexist} -> File.read(path)
        error -> error
      end
    after
      File.rm(temp)
    end
  end
end
