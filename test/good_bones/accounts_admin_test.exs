defmodule GoodBones.AccountsAdminTest do
  use GoodBones.DataCase, async: true, group: :sign_in
  import GoodBones.AccountFixtures
  alias GoodBones.Accounts
  alias GoodBones.Accounts.{Admin, Cleanup, Session, User}

  setup do
    {admin, token} = sign_in(user(admin: true))
    %{admin: admin, token: token}
  end

  test "create ordinary users and admins, and never change an existing account", %{admin: admin} do
    assert {:ok, %{admin: false, enabled: true} = plain} =
             Admin.create_user(admin, %{"email" => " New@Example.invalid "})

    assert plain.email == "new@example.invalid"

    assert {:ok, %{admin: true}} =
             Admin.create_user(admin, %{"email" => "boss@example.invalid", "admin" => "true"})

    assert {:error, changeset} =
             Admin.create_user(admin, %{"email" => "new@example.invalid", "admin" => "true"})

    assert %{email: ["has already been taken"]} = errors_on(changeset)
    refute Repo.get!(User, plain.id).admin

    for email <- [nil, "", "no-at-sign", "a b@example.invalid", "a@b\0", %{}],
        do: assert({:error, _} = Admin.create_user(admin, %{"email" => email}))

    assert {%{id: id}, _} = sign_in(plain)
    assert id == plain.id
    assert ["create_admin", "create_user", "create_admin"] = actions()
  end

  test "disable ends every session, and enable does not bring them back", %{admin: admin} do
    user = user()
    {_, own} = sign_in(user)
    {_, other_admin} = sign_in(user(admin: true))
    {:ok, acting} = Accounts.impersonate(other_admin, user.id)

    assert {:ok, ended} = Admin.disable(admin, user.id)
    assert Enum.sort(ended) == Enum.sort(for t <- [own, acting], do: :crypto.hash(:sha256, t))
    assert {:ok, []} = Admin.disable(admin, user.id)
    assert {:ok, []} = Admin.enable(admin, user.id)
    for token <- [own, acting], do: refute(Accounts.current_user(token))

    assert ["enable", "disable", "impersonation_revoke", "impersonation_start" | _] = actions()
    assert Accounts.admin?(admin)
  end

  test "an admin cannot lose their own access here", %{admin: admin, token: token} do
    assert {:error, :own_account} = Admin.disable(admin, admin.id)
    assert {:error, :own_account} = Admin.disable(admin, String.upcase(admin.id))
    Repo.query!("UPDATE login_codes SET requested_at = requested_at - interval '61 seconds'")
    {_, second} = sign_in(admin)
    assert {:ok, [_]} = Admin.end_sessions(admin, admin.id)
    assert Accounts.current_user(token)
    refute Accounts.current_user(second)
  end

  test "each change checks the live session of the admin", %{admin: admin, token: token} do
    {plain, _} = sign_in(user())
    target = user()
    Repo.update_all(from(u in User, where: u.id == ^target.id), set: [enabled: false])

    changes = [
      &Admin.create_user(&1, %{"email" => "x@example.invalid"}),
      &Admin.disable(&1, target.id),
      &Admin.enable(&1, target.id),
      &Admin.end_sessions(&1, target.id)
    ]

    for change <- changes,
        actor <- [plain, %{plain | admin: true}, user(admin: true), nil],
        do: assert({:error, :unauthorized} = change.(actor))

    for id <- [Ecto.UUID.generate(), "invalid"],
        do: assert({:error, :not_found} = Admin.disable(admin, id))

    Accounts.revoke_session(token)
    for change <- changes, do: assert({:error, :unauthorized} = change.(admin))
    refute Repo.get!(User, target.id).enabled
  end

  test "the list has pages, search, live sessions and current impersonation", %{admin: admin} do
    for n <- 10..34, do: {:ok, _} = Accounts.create_user("page#{n}@example.invalid")
    first = Admin.list_users("PAGE", 1)
    second = Admin.list_users("page", 2)
    assert {length(first.entries), first.more?} == {20, true}
    assert {length(second.entries), second.more?} == {5, false}
    emails = for %{user: user} <- first.entries ++ second.entries, do: user.email
    assert emails == for(n <- 10..34, do: "page#{n}@example.invalid")
    # Wildcards of LIKE have no meaning here.
    assert %{entries: []} = Admin.list_users("page%")

    {helper, token} = sign_in(user(admin: true))
    target = List.last(second.entries).user
    {:ok, _} = Accounts.impersonate(token, target.id)
    helper_email = helper.email
    assert %{entries: [entry]} = Admin.list_users("page34")
    assert %{sessions: 0, impersonated_by: [^helper_email]} = entry
    assert %{entries: [%{sessions: 1, impersonated_by: []}]} = Admin.list_users(admin.email)
  end

  test "cleanup removes expired sessions only", %{admin: admin} do
    sign_in(user())

    Repo.update_all(
      from(s in Session,
        where: s.user_id != ^admin.id,
        update: [set: [expires_at: fragment("now()")]]
      ),
      []
    )

    assert :ok = Cleanup.perform(%Oban.Job{})
    assert [%{user_id: id}] = Repo.all(Session)
    assert id == admin.id
  end

  defp actions, do: for(%{event: event} <- Admin.events(50), do: event.action)
end
