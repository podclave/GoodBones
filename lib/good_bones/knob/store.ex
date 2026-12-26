defmodule GoodBones.Knob.Store do
  @moduledoc false
  alias GoodBones.{Accounts, Knob, Repo, Secrets}

  def write(key, op, value, actor, expected) do
    name = Atom.to_string(key)

    Repo.transact(fn ->
      # Serialize the first write as well as updates, before assigning an event id.
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", ["knob:" <> name])
      unless Accounts.admin?(actor, lock: true), do: Repo.rollback(:unauthorized)
      {revision, _, _, _} = latest(name)

      if expected in [:any, revision] do
        ref =
          if op == :set do
            Secrets.create!(Jason.encode!(value), "knob:" <> name) |> Ecto.UUID.dump!()
          end

        [[id]] =
          Repo.query!(
            """
            INSERT INTO knob_events (key, action, actor_id, secret_id, inserted_at)
            VALUES ($1, $2, $3, $4, now()) RETURNING id
            """,
            [name, Atom.to_string(op), Ecto.UUID.dump!(actor.id), ref],
            log: false
          ).rows

        {:ok, id}
      else
        {:error, :stale}
      end
    end)
  end

  def read(key) do
    name = Atom.to_string(key)

    case latest(name) do
      {id, "clear", nil, _} ->
        {:ok, {id, :default}}

      {id, "set", ref, payload} when is_binary(ref) and is_binary(payload) ->
        with {:ok, bytes} <- Secrets.open(ref, payload, "knob:" <> name),
             {:ok, value} <- Jason.decode(bytes),
             true <- Knob.valid?(key, value) do
          {:ok, {id, {:set, value}}}
        else
          _ -> {:error, {:invalid, id}}
        end

      {id, _, _, _} ->
        {:error, {:invalid, id}}
    end
  end

  # One snapshot includes the current reference and ciphertext, even during replacement.
  defp latest(name) do
    case Repo.query!(
           """
           SELECT e.id, e.action, e.secret_id, s.ciphertext FROM knob_events e
           LEFT JOIN secrets s ON s.id = e.secret_id
           WHERE e.key=$1 ORDER BY e.id DESC LIMIT 1
           """,
           [name],
           log: false
         ).rows do
      [] -> {0, "clear", nil, nil}
      [[revision, action, ref, payload]] -> {revision, action, ref, payload}
    end
  end

  @doc "The newest changes, without their values."
  def history(limit \\ 10) do
    Repo.query!(
      """
      SELECT e.id, e.key, e.action, coalesce(u.email, e.actor_id::text), e.inserted_at
      FROM knob_events e LEFT JOIN users u ON u.id = e.actor_id
      ORDER BY e.id DESC LIMIT $1
      """,
      [limit],
      log: false
    ).rows
  end

  @doc "The value before and after one change. Each is `:default`, `{:set, value}` or `:unavailable`."
  def change(id) do
    rows =
      Repo.query!(
        """
        SELECT e.key, e.action, e.secret_id, s.ciphertext FROM knob_events e
        LEFT JOIN secrets s ON s.id = e.secret_id
        WHERE e.key = (SELECT key FROM knob_events WHERE id = $1) AND e.id <= $1
        ORDER BY e.id DESC LIMIT 2
        """,
        [id],
        log: false
      ).rows

    case Enum.map(rows, &decode/1) do
      [] -> {:error, :not_found}
      [to] -> {:ok, %Knob.Change{from: :default, to: to}}
      [to, from] -> {:ok, %Knob.Change{from: from, to: to}}
    end
  end

  # An old value can break a newer rule or belong to a removed key. Show it anyway.
  defp decode([_, "clear", _, _]), do: :default

  defp decode([name, "set", ref, payload]) when is_binary(payload) do
    with {:ok, bytes} <- Secrets.open(ref, payload, "knob:" <> name),
         {:ok, value} <- Jason.decode(bytes) do
      {:set, value}
    else
      _ -> :unavailable
    end
  end

  defp decode(_), do: :unavailable
end
