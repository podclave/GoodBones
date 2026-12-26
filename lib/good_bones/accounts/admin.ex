defmodule GoodBones.Accounts.Admin do
  @moduledoc """
  What an admin can do to accounts. Each change checks the admin's own session again
  and records an account event, all in one transaction. The first admin comes from
  `GoodBones.Accounts.create_user/2` in a trusted console.
  """
  import Ecto.Query
  alias GoodBones.{Accounts, Repo}
  alias GoodBones.Accounts.{Event, Session, User}

  @page_size 20

  @doc """
  One page of users whose address contains `search`, sorted by address. Each entry has
  the number of live sessions and the addresses of admins who impersonate the user now.
  """
  def list_users(search \\ "", page \\ 1) do
    rows =
      Repo.all(
        from(u in User,
          where: fragment("position(? in ?) > 0", ^clean(search), u.email),
          order_by: u.email,
          offset: ^((page - 1) * @page_size),
          limit: ^(@page_size + 1)
        ),
        log: false
      )

    users = Enum.take(rows, @page_size)
    live = live_sessions(Enum.map(users, & &1.id))

    entries =
      for user <- users do
        %{
          user: user,
          sessions: Enum.count(live, &(&1.owner == user.id)),
          impersonated_by: for(s <- live, s.target == user.id, uniq: true, do: s.email)
        }
      end

    %{entries: entries, more?: length(rows) > @page_size}
  end

  defp live_sessions(ids) do
    Repo.all(
      from(s in Session,
        join: owner in assoc(s, :user),
        where: s.expires_at > fragment("now()"),
        where:
          s.user_id in ^ids or
            (s.impersonated_user_id in ^ids and owner.enabled and owner.admin),
        select: %{owner: s.user_id, target: s.impersonated_user_id, email: owner.email}
      ),
      log: false
    )
  end

  defp clean(text) when is_binary(text) and byte_size(text) <= 320 do
    if String.valid?(text) and not String.contains?(text, <<0>>),
      do: text |> String.trim() |> String.downcase(),
      else: ""
  end

  defp clean(_), do: ""

  @doc "The newest account events. An address is nil if the account no longer exists."
  def events(limit \\ 10) do
    Repo.all(
      from(e in Event,
        left_join: actor in User,
        on: actor.id == e.actor_id,
        left_join: target in User,
        on: target.id == e.target_id,
        order_by: [desc: e.id],
        limit: ^limit,
        select: %{event: e, actor: actor.email, target: target.email}
      ),
      log: false
    )
  end

  @doc "Add an ordinary user or an admin. An existing account is never changed."
  def create_user(actor, attrs) do
    change(actor, fn ->
      attrs |> Accounts.new_user_changeset() |> Accounts.insert_user(actor.id)
    end)
  end

  @doc """
  Block a user until `enable/2`. This also ends every session that acts as the user, so
  the user must sign in again later. Returns the ended sessions. An admin cannot disable
  their own account, so at least one enabled admin always remains.
  """
  def disable(actor, id) do
    on_user(actor, id, fn user ->
      if user.id == actor.id do
        {:error, :own_account}
      else
        ended = delete_sessions(actor, user)
        set_enabled(actor, user, false, "disable")
        {:ok, ended}
      end
    end)
  end

  @doc "Let a disabled user sign in again. Their old sessions do not come back."
  def enable(actor, id) do
    on_user(actor, id, fn user ->
      set_enabled(actor, user, true, "enable")
      {:ok, []}
    end)
  end

  @doc """
  End every session that acts as the user, including an admin's impersonation. The user
  can sign in again at once. For the admin's own account, keep the current session.
  """
  def end_sessions(actor, id) do
    on_user(actor, id, fn user ->
      ended = delete_sessions(actor, user)
      Accounts.record(actor.id, user.id, "end_sessions")
      {:ok, ended}
    end)
  end

  defp set_enabled(_, %{enabled: enabled}, enabled, _), do: :ok

  defp set_enabled(actor, user, enabled, action) do
    user |> Ecto.Changeset.change(enabled: enabled) |> Repo.update!(log: false)
    Accounts.record(actor.id, user.id, action)
  end

  defp delete_sessions(actor, user) do
    {_, sessions} =
      Repo.delete_all(
        from(s in Session,
          where: s.user_id == ^user.id or s.impersonated_user_id == ^user.id,
          where: s.token_hash != ^actor.session_hash,
          select: s
        ),
        log: false
      )

    for %{impersonated_user_id: target} = session when target != nil <- sessions,
        do: Accounts.record(session.user_id, target, "impersonation_revoke")

    Enum.map(sessions, & &1.token_hash)
  end

  defp on_user(actor, id, fun) do
    change(actor, fn ->
      with {:ok, id} <- Ecto.UUID.cast(id),
           # A sign-in locks this row too, so it cannot add a session at the same moment.
           %User{} = user <-
             Repo.one(from(u in User, where: u.id == ^id, lock: "FOR UPDATE"), log: false) do
        fun.(user)
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  # One change at a time. Otherwise two admins could disable each other.
  defp change(actor, fun) do
    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended('accounts:admin', 0))")
      if Accounts.admin?(actor, lock: true), do: fun.(), else: {:error, :unauthorized}
    end)
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, :unavailable}
  end
end
