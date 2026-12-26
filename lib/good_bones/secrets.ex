defmodule GoodBones.Secrets do
  @moduledoc "Store encrypted bytes once. Other tables hold a foreign key to this row."

  alias GoodBones.{Repo, Vault}

  @spec create!(binary(), binary()) :: Ecto.UUID.t()
  def create!(bytes, purpose \\ "general")

  def create!(bytes, purpose)
      when is_binary(purpose) and is_binary(bytes) and byte_size(bytes) > 0 do
    id = Ecto.UUID.bingenerate()
    # Bind the ciphertext to this reference to reject swapped rows.
    payload =
      Vault.encrypt!(<<id::binary, byte_size(purpose)::32, purpose::binary, bytes::binary>>)

    Repo.query!(
      "INSERT INTO secrets (id, ciphertext, inserted_at) VALUES ($1, $2, now())",
      [id, payload],
      log: false
    )

    Ecto.UUID.load!(id)
  end

  def create!(_, _),
    do: raise(ArgumentError, "expected nonempty secret bytes and a binary purpose")

  @spec fetch(Ecto.UUID.t(), binary()) :: {:ok, binary()} | {:error, :unavailable}
  def fetch(reference, purpose \\ "general") when is_binary(purpose) do
    with {:ok, id} <- Ecto.UUID.dump(reference),
         [[payload]] <-
           Repo.query!("SELECT ciphertext FROM secrets WHERE id = $1", [id], log: false).rows do
      open(id, payload, purpose)
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc "Delete a secret that is no longer in use. A missing one is not an error."
  @spec delete(Ecto.UUID.t()) :: :ok
  def delete(reference) do
    Repo.query!("DELETE FROM secrets WHERE id = $1", [Ecto.UUID.dump!(reference)], log: false)
    :ok
  end

  @doc "Authenticate ciphertext fetched with its binary UUID in a single query."
  def open(<<_::128>> = id, payload, purpose) when is_binary(payload) and is_binary(purpose) do
    size = byte_size(purpose)

    case decrypt(payload) do
      {:ok, <<^id::binary-size(16), ^size::32, ^purpose::binary-size(^size), bytes::binary>>} ->
        {:ok, bytes}

      _ ->
        {:error, :unavailable}
    end
  end

  # A truncated cipher header may fail before authentication.
  defp decrypt(payload) do
    Vault.decrypt(payload)
  rescue
    _ in [MatchError, ArgumentError, FunctionClauseError] -> :error
  end
end
