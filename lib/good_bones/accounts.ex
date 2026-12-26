defmodule GoodBones.Accounts do
  @moduledoc """
  Sign in enabled users with a code and an opaque browser challenge. `@sign_in_for`
  says whether a valid code can also create an ordinary user.
  """
  import Ecto.Query
  alias GoodBones.Repo
  alias GoodBones.Accounts.{Event, LoginCode, Session, User}

  # Who can sign in? This line is the only place to change it.
  #
  #   :existing_users  Any enabled account that already exists.
  #   :anyone          Also a person who proves a new email address. The first correct code
  #                    creates an enabled, ordinary user. Before you choose this, protect
  #                    the sign-in page and your mail quota from abuse.
  #
  # Neither choice changes an existing account. A disabled user stays out.
  @sign_in_for :existing_users

  @doc "The sign-in policy compiled into this node. Never take it from a browser."
  def sign_in_for, do: @sign_in_for

  @doc "Provision an account from trusted code. Existing accounts are never promoted."
  def create_user(email, opts \\ []) do
    changeset = email |> normalize() |> user_changeset(Keyword.get(opts, :admin, false))
    Repo.transact(fn -> insert_user(changeset, nil) end)
  end

  @doc "The form for a new account. Only `GoodBones.Accounts.Admin` and the console save it."
  def new_user_changeset(attrs) do
    changeset = Ecto.Changeset.cast(%User{}, attrs, [:email, :admin])
    email = Ecto.Changeset.get_field(changeset, :email)

    changeset
    |> Ecto.Changeset.change(email: normalize(email))
    |> validate_user()
  end

  @doc false
  def insert_user(changeset, actor_id) do
    with {:ok, user} <- Repo.insert(changeset, log: false) do
      record(actor_id, user.id, if(user.admin, do: "create_admin", else: "create_user"))
      {:ok, user}
    end
  end

  defp user_changeset(email, admin) do
    %User{admin: admin}
    |> Ecto.Changeset.change(email: email)
    |> validate_user()
  end

  defp validate_user(changeset) do
    changeset
    |> Ecto.Changeset.validate_required(:email)
    |> Ecto.Changeset.validate_length(:email, max: 254)
    |> Ecto.Changeset.validate_format(:email, ~r/\A[^@\s,;<>]+@[^@\s,;<>]+\z/)
    |> Ecto.Changeset.unique_constraint(:email)
  end

  @doc """
  Return an enabled user's ID after proof of the address. Create an ordinary user only
  if none has that address. An existing user keeps its role and disabled state.
  """
  def ensure_enabled(user_id, email) do
    # Another code or an administrator can create the same address at this moment.
    if is_nil(user_id) do
      email
      |> user_changeset(false)
      |> Repo.insert!(on_conflict: :nothing, conflict_target: :email, log: false)
    end

    # Lock the user until the session exists, so that disabling cannot race it.
    Repo.query!(
      "SELECT id FROM users WHERE (id = $1 OR email = $2) AND enabled FOR UPDATE",
      [user_id, email],
      log: false
    ).rows
    |> case do
      [[id]] -> {:ok, id}
      [] -> :error
    end
  end

  defp normalize(email) when is_binary(email) and byte_size(email) <= 320 do
    if String.valid?(email) and not String.contains?(email, <<0>>),
      do: email |> String.trim() |> String.downcase()
  end

  defp normalize(_), do: nil

  @doc "Return an opaque browser handle for every request. HTTP callers supply the peer IP."
  def request_code(email, previous \\ nil, ip \\ {127, 0, 0, 1}, sign_in_for \\ @sign_in_for)
      when sign_in_for in [:existing_users, :anyone] do
    email = normalize(email)
    new? = sign_in_for == :anyone and user_changeset(email, false).valid?
    LoginCode.request(email, previous, ip, new?)
  end

  @doc """
  Remove the sign-in limits of one address, from a trusted console only. This also
  cancels its pending codes. Other addresses keep their codes and counts. The result
  does not show whether the address has an account.
  """
  def clear_sign_in_limits(email) do
    changeset = email |> normalize() |> user_changeset(false)

    if changeset.valid?,
      do: LoginCode.clear(changeset.changes.email),
      else: {:error, :invalid_address}
  end

  @doc "Use a code once. A code for a new address also needs `:anyone` at this moment."
  def verify_code(challenge, code, sign_in_for \\ @sign_in_for)

  def verify_code(challenge, code, sign_in_for)
      when is_binary(challenge) and byte_size(challenge) == 43 do
    # Commit failed guesses as well as successful session creation.
    {:ok, result} =
      Repo.transact(fn ->
        case LoginCode.redeem(challenge, code, sign_in_for == :anyone) do
          {:ok, id} -> {:ok, {:ok, issue_session(id)}}
          :error -> {:ok, {:error, :invalid_code}}
        end
      end)

    result
  end

  def verify_code(_, _, _), do: {:error, :invalid_code}

  defp random_token, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  defp digest(token), do: :crypto.hash(:sha256, token)

  defp issue_session(user_id) do
    token = random_token()

    # The browser cookie in GoodBonesWeb.Endpoint has the same lifetime.
    Repo.query!(
      "INSERT INTO user_sessions (user_id, token_hash, expires_at) VALUES ($1,$2,now() + interval '14 days')",
      [user_id, digest(token)],
      log: false
    )

    token
  end

  def current_user(token) when is_binary(token), do: session_user(digest(token))
  def current_user(_), do: nil

  @doc "Check that this user's session still gives the same identity."
  def current?(%User{id: id, impersonated_by: by, session_hash: hash}) when is_binary(hash),
    do: match?(%{id: ^id, impersonated_by: ^by}, session_user(hash))

  def current?(_), do: false

  defp session_user(hash) do
    # The session owner never changes. Resolve privileges from the target alone.
    query =
      from [owner, s] in session_query(hash),
        left_join: target in User,
        on: target.id == s.impersonated_user_id,
        where:
          is_nil(s.impersonated_user_id) or (owner.admin and target.enabled and not target.admin),
        select: {owner, target}

    case Repo.one(query, log: false) do
      nil ->
        nil

      {owner, nil} ->
        %{owner | session_hash: hash}

      {owner, target} ->
        %{target | session_hash: hash, impersonated_by: Map.take(owner, [:id, :email])}
    end
  end

  defp session_query(hash) do
    from u in User,
      join: s in Session,
      on: s.user_id == u.id,
      where: s.token_hash == ^hash and s.expires_at > fragment("now()") and u.enabled
  end

  @doc "Recheck the current session and admin flag. For writes, lock both rows until commit."
  def admin?(user, opts \\ [])

  def admin?(%User{id: id, session_hash: hash}, opts) when is_binary(hash) do
    query =
      from [u, s] in session_query(hash),
        where: u.id == ^id and u.admin and is_nil(s.impersonated_user_id)

    query = if opts[:lock], do: lock(query, "FOR SHARE"), else: query
    Repo.one(query, log: false) != nil
  end

  def admin?(_, _), do: false

  @doc "Change one live admin session to an enabled, ordinary user. Keep the original expiry."
  def impersonate(token, target_id) when is_binary(token) and is_binary(target_id) do
    case Ecto.UUID.dump(target_id) do
      {:ok, id} -> start_impersonation(digest(token), id)
      :error -> {:error, :forbidden}
    end
  end

  def impersonate(_, _), do: {:error, :forbidden}

  # Lock user rows before session rows, as `Accounts.Admin` does. The opposite order can
  # deadlock when an admin is disabled while they sign out or start to impersonate.
  defp lock_users(hash, target \\ nil) do
    Repo.query!(
      """
      SELECT id FROM users
      WHERE id = $2 OR id = (SELECT user_id FROM user_sessions WHERE token_hash = $1)
      ORDER BY id FOR SHARE
      """,
      [hash, target],
      log: false
    )
  end

  defp start_impersonation(hash, target) do
    Repo.transact(fn ->
      lock_users(hash, target)

      rows =
        Repo.query!(
          """
          SELECT s.user_id FROM user_sessions s
          JOIN users a ON a.id = s.user_id
          JOIN users t ON t.id = $2
          WHERE s.token_hash = $1 AND s.expires_at > now() AND s.impersonated_user_id IS NULL
            AND a.admin AND a.enabled AND NOT t.admin AND t.enabled AND t.id <> a.id
          FOR UPDATE OF s
          """,
          [hash, target],
          log: false
        ).rows

      case rows do
        [[actor]] ->
          record(actor, target, "impersonation_start")
          {:ok, rotate(hash, target)}

        [] ->
          {:error, :forbidden}
      end
    end)
  end

  @doc "Only an explicit logout can return to the original admin."
  def logout(token), do: finish_session(token, :logout)

  def revoke_session(token) do
    :signed_out = finish_session(token, :revoke)
    :ok
  end

  defp finish_session(nil, _), do: :signed_out

  defp finish_session(token, mode) do
    hash = digest(token)

    {:ok, result} =
      Repo.transact(fn ->
        lock_users(hash)

        rows =
          Repo.query!(
            """
            SELECT s.user_id, s.impersonated_user_id, a.enabled AND a.admin AND s.expires_at > now()
            FROM user_sessions s JOIN users a ON a.id = s.user_id
            WHERE s.token_hash = $1
            FOR UPDATE OF s
            """,
            [hash],
            log: false
          ).rows

        case rows do
          [[actor, target, true]] when mode == :logout and not is_nil(target) ->
            record(actor, target, "impersonation_return")
            {:ok, {:restored, rotate(hash, nil)}}

          [[actor, target, _]] ->
            if target, do: record(actor, target, "impersonation_revoke")
            Repo.query!("DELETE FROM user_sessions WHERE token_hash=$1", [hash], log: false)
            {:ok, :signed_out}

          [] ->
            {:ok, :signed_out}
        end
      end)

    result
  end

  defp rotate(hash, target) do
    token = random_token()

    Repo.query!(
      "UPDATE user_sessions SET token_hash=$2, impersonated_user_id=$3 WHERE token_hash=$1",
      [hash, digest(token), target],
      log: false
    )

    token
  end

  @doc false
  # Call it in the transaction of the change. No actor means a trusted console.
  def record(actor, target, action) do
    Repo.insert!(%Event{actor_id: uuid(actor), target_id: uuid(target), action: action},
      log: false
    )
  end

  # The SQL in this module gives raw IDs. The schemas give text.
  defp uuid(<<_::128>> = raw), do: Ecto.UUID.load!(raw)
  defp uuid(id), do: id
end
