defmodule GoodBonesWeb.ImpersonationTest do
  use GoodBones.DataCase, async: false

  import GoodBones.AccountFixtures
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Plug.Conn
  alias GoodBones.{Accounts, Knob}

  @endpoint GoodBonesWeb.Endpoint

  setup do
    admin = user(admin: true)
    target = user()
    conn = signed_in_conn(admin)
    %{admin: admin, target: target, conn: conn}
  end

  test "only admins can list users and only eligible targets have a POST action", %{
    conn: conn,
    admin: admin,
    target: target
  } do
    other = user(admin: true)
    disabled = change_user(user(), enabled: false)
    html = conn |> get("/admin/users") |> html_response(200)
    assert html =~ target.email
    assert html =~ "Disabled"
    assert html =~ path(target)
    for excluded <- [other, admin, disabled], do: refute(html =~ path(excluded))
    assert redirected_to(get(build_conn(), "/admin/users")) == "/login"
    assert redirected_to(post(build_conn(), path(target))) == "/login"
    ordinary = signed_in_conn(user())
    assert get(ordinary, "/admin/users").status == 403
    assert post(ordinary, path(target)).status == 403

    for id <- [admin.id, other.id, disabled.id, Ecto.UUID.generate(), "invalid"] do
      assert post(conn, "/admin/users/#{id}/impersonate").status == 403
    end

    assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
      conn |> put_private(:plug_skip_csrf_protection, false) |> post(path(target))
    end

    assert events() == []
  end

  test "one logout returns to the authenticated owner and a second signs out", %{
    conn: conn,
    admin: admin,
    target: target
  } do
    page = get(conn, "/admin/users")
    old = get_session(page, :user_token)
    expiry = expiry()
    @endpoint.subscribe(get_session(page, :live_socket_id))
    forged = %{"prev_user_id" => user(admin: true).id, "admin" => true}
    switched = post(recycle(page), path(target), forged)
    assert redirected_to(switched) == "/"
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    token = get_session(switched, :user_token)
    refute get_session(switched, :prev_user_id)
    refute Accounts.current_user(old)
    assert redirected_to(get(recycle(page), "/admin/users")) == "/login"
    effective = Accounts.current_user(token)
    assert effective.id == target.id
    assert effective.impersonated_by.id == admin.id
    refute effective.admin
    refute Accounts.admin?(effective)
    assert expiry() == expiry

    home = get(recycle(switched), "/")
    html = html_response(home, 200)
    assert html =~ "Impersonating #{target.email}"
    assert html =~ admin.email
    assert html =~ ~s(action="/logout")
    assert html =~ "Return to admin"
    refute html =~ "/admin/"
    assert redirected_to(get(recycle(home), "/login")) == "/"
    assert html_response(get(recycle(home), "/"), 200) =~ "Impersonating"
    @endpoint.subscribe(get_session(home, :live_socket_id))
    restored = post(recycle(home), "/logout", forged)
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    assert redirected_to(restored) == "/"
    refute Accounts.current_user(token)
    restored_user = Accounts.current_user(get_session(restored, :user_token))
    assert restored_user.id == admin.id
    assert Accounts.admin?(restored_user)
    refute restored_user.impersonated_by
    assert expiry() == expiry
    assert redirected_to(post(recycle(home), "/logout")) == "/login"
    assert get(recycle(restored), "/admin/users").status == 200
    logout = post(recycle(restored), "/logout", forged)
    assert redirected_to(logout) == "/login"
    refute Repo.exists?("user_sessions")

    assert events() == [
             [admin.id, target.id, "impersonation_start"],
             [admin.id, target.id, "impersonation_return"]
           ]
  end

  test "no chaining, admin writes or continued use of the old LiveView", %{
    conn: conn,
    target: target
  } do
    {:ok, view, _} = live(conn, "/admin/knobs")
    view |> element("#edit-sweep_seconds") |> render_click()
    switched = post(conn, path(target))
    token = get_session(switched, :user_token)
    effective = Accounts.current_user(token)

    for route <- ["/admin/users", "/admin/knobs", "/admin/sweep", "/admin/hot-patches"] do
      assert get(recycle(switched), route).status == 403
    end

    other = user()
    assert post(recycle(switched), path(other)).status == 403
    assert {:error, :forbidden} = Accounts.impersonate(token, other.id)
    forged = %{effective | admin: true, id: effective.impersonated_by.id}
    assert {:error, :unauthorized} = Knob.set(:sweep_seconds, 3, actor: forged)
    assert {:error, {:redirect, %{to: "/"}}} = render_submit(view, "save", %{"value" => "11"})
    refute Repo.exists?("knob_events")
    assert length(events()) == 1
  end

  for change <- [:disabled, :demoted, :expired, :revoked] do
    test "logout cannot restore a #{change} admin session", %{
      conn: conn,
      admin: admin,
      target: target
    } do
      switched = post(conn, path(target))
      token = get_session(switched, :user_token)

      case unquote(change) do
        :disabled -> change_user(admin, enabled: false)
        :demoted -> change_user(admin, admin: false)
        :expired -> Repo.query!("UPDATE user_sessions SET expires_at = now()")
        :revoked -> Accounts.revoke_session(token)
      end

      refute Accounts.current_user(token)
      assert redirected_to(post(recycle(switched), "/logout")) == "/login"
      refute Repo.exists?("user_sessions")

      assert events() == [
               [admin.id, target.id, "impersonation_start"],
               [admin.id, target.id, "impersonation_revoke"]
             ]
    end
  end

  test "a disabled or promoted target cannot continue or acquire admin access", %{
    conn: conn,
    admin: admin,
    target: target
  } do
    switched = post(conn, path(target))
    token = get_session(switched, :user_token)
    target = change_user(target, enabled: false)
    refute Accounts.current_user(token)
    change_user(target, enabled: true, admin: true)
    refute Accounts.current_user(token)
    assert redirected_to(get(recycle(switched), "/admin/users")) == "/login"
    assert {:error, :forbidden} = Accounts.impersonate(token, user().id)
    back = post(recycle(switched), "/logout")
    assert Accounts.current_user(get_session(back, :user_token)).id == admin.id
  end

  test "revocation by owner still finds the session and leaves the target's own login intact", %{
    conn: conn,
    admin: admin,
    target: target
  } do
    {_, own_token} = sign_in(target)
    switched = post(conn, path(target))
    Repo.query!("DELETE FROM user_sessions WHERE user_id=$1", [Ecto.UUID.dump!(admin.id)])
    assert redirected_to(post(recycle(switched), "/logout")) == "/login"
    assert Accounts.current_user(own_token).id == target.id
    refute Accounts.current_user(own_token).impersonated_by
  end

  defp change_user(user, changes),
    do: user |> Ecto.Changeset.change(changes) |> Repo.update!(log: false)

  defp path(user), do: "/admin/users/#{user.id}/impersonate"

  defp events do
    Repo.query!(
      "SELECT actor_id::text, target_id::text, action FROM account_events WHERE actor_id IS NOT NULL ORDER BY id"
    ).rows
  end

  defp expiry do
    [[expires]] = Repo.query!("SELECT expires_at FROM user_sessions").rows
    expires
  end
end
