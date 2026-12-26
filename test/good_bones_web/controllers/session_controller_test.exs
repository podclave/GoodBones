defmodule GoodBonesWeb.SessionControllerTest do
  use GoodBones.DataCase, async: true, group: :sign_in
  import GoodBones.AccountFixtures
  import Phoenix.ConnTest
  import Plug.Conn
  alias GoodBones.Accounts
  @endpoint GoodBonesWeb.Endpoint
  @moduletag sign_in_for: Accounts.sign_in_for()

  test "login renews the browser session, and logout revokes even a saved copy" do
    user = user()
    conn = build_conn() |> init_test_session(%{before_login: true})
    request = post(conn, "/login", %{"email" => user.email, "admin" => "true"})
    assert redirected_to(request) == "/login/code"
    code = delivered_code()
    page = get(recycle(request), "/login/code")
    assert html_response(page, 200) =~ "verify-code"
    refute page.resp_body =~ user.email
    refute page.resp_body =~ code

    login = post(recycle(page), "/login/code", %{"code" => code, "admin" => true})
    assert redirected_to(login) == "/"
    refute get_session(login, :challenge)
    refute get_session(login, :before_login)
    token = get_session(login, :user_token)
    assert Accounts.current_user(token).id == user.id

    # The browser keeps the cookie for as long as the server keeps the session.
    [[seconds]] =
      Repo.query!("SELECT extract(epoch FROM expires_at - now())::int FROM user_sessions").rows

    assert login.resp_cookies["_good_bones_session"].max_age == seconds
    home = get(recycle(login), "/")
    assert html_response(home, 200) =~ user.email
    refute home.resp_body =~ "/admin"
    refute home.resp_body =~ token
    assert get(recycle(home), "/admin/knobs").status == 403
    assert get(recycle(home), "/admin/sweep").status == 403

    GoodBonesWeb.Endpoint.subscribe(get_session(home, :live_socket_id))
    logout = post(recycle(home), "/logout")
    assert redirected_to(logout) == "/login"
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    refute Accounts.current_user(token)
    assert redirected_to(get(recycle(home), "/")) == "/login"
    assert redirected_to(get(recycle(logout), "/")) == "/login"
    assert post(recycle(page), "/login/code", %{"code" => code}).status == 422
  end

  test "disabled and invalid addresses get the same response with no mail or user creation" do
    disabled = user()
    Repo.update_all("users", set: [enabled: false])

    for email <- [disabled.email, "invalid", nil, %{"bad" => "input"}] do
      request = post(build_conn(), "/login", %{"email" => email})
      assert redirected_to(request) == "/login/code"
      assert html_response(get(recycle(request), "/login/code"), 200) =~ "verify-code"
      failed = post(recycle(request), "/login/code", %{"code" => "invalid"})
      assert html_response(failed, 422) =~ "Invalid or expired code"
      refute get_session(failed, :user_token)
    end

    deliver_mail()
    refute_received {:email, _}
    refute Repo.exists?("user_sessions")
    assert Repo.aggregate("users", :count) == 1
  end

  test "requests queue only an opaque ID and use the compiled policy for new addresses", %{
    sign_in_for: policy
  } do
    user = user()
    unknown = "unknown@example.invalid"
    forged = if policy == :anyone, do: "existing_users", else: "anyone"

    for email <- [user.email, unknown] do
      request = post(build_conn(), "/login", %{"email" => email, "sign_in_for" => forged})
      assert redirected_to(request) == "/login/code"
      assert byte_size(get_session(request, :challenge)) == 43
      assert html_response(get(recycle(request), "/login/code"), 200) =~ "verify-code"
      failed = post(recycle(request), "/login/code", %{"code" => "invalid"})
      assert html_response(failed, 422) =~ "Invalid or expired code"
      refute get_session(failed, :user_token)
    end

    assert Repo.aggregate("users", :count) == 1
    refute_received {:email, _}
    assert [[2]] = Repo.query!("SELECT count(*) FROM login_codes WHERE code_hash IS NULL").rows
    jobs = Repo.all_by(Oban.Job, queue: "mail")
    assert length(jobs) == 2

    for job <- jobs do
      assert %{"id" => id} = job.args
      assert job.args == %{"id" => Ecto.UUID.cast!(id)}
    end

    assert %{success: 2} = deliver_mail()
    email = user.email
    assert_received {:email, %{to: [{"", ^email}]}}
    if policy == :anyone, do: assert_received({:email, %{to: [{"", ^unknown}]}})
    refute_received {:email, _}
  end

  test "unknown addresses count against the peer despite forged forwarding headers", %{
    sign_in_for: policy
  } do
    user = user()

    for n <- 1..8 do
      conn = put_req_header(build_conn(), "x-forwarded-for", "192.0.2.#{n}")
      request = post(conn, "/login", %{"email" => "absent-#{n}@example.invalid"})
      assert redirected_to(request) == "/login/code"
    end

    blocked = post(build_conn(), "/login", %{"email" => user.email})
    assert redirected_to(blocked) == "/login/code"
    assert Repo.aggregate("login_codes", :count) == 8
    assert %{success: 8} = deliver_mail()

    if policy == :anyone do
      for n <- 1..8 do
        email = "absent-#{n}@example.invalid"
        assert_received {:email, %{to: [{"", ^email}]}}
      end
    end

    refute_received {:email, _}

    other = %{build_conn() | remote_ip: {192, 0, 2, 123}}
    request = post(other, "/login", %{"email" => user.email})

    assert redirected_to(post(recycle(request), "/login/code", %{"code" => delivered_code()})) ==
             "/"
  end

  test "changing IPv6 host bits keeps the same request limit within a /64" do
    for n <- 1..9 do
      conn = %{build_conn() | remote_ip: {0x2001, 0xDB8, 0, 1, n, n, n, n}}
      request = post(conn, "/login", %{"email" => "absent-#{n}@example.invalid"})
      assert redirected_to(request) == "/login/code"
    end

    assert Repo.aggregate("login_codes", :count) == 8

    other = %{build_conn() | remote_ip: {0x2001, 0xDB8, 0, 2, 0, 0, 0, 1}}
    email = user().email
    post(other, "/login", %{"email" => email})
    assert %{success: 9} = deliver_mail()
    assert_received {:email, %{to: [{"", ^email}]}}
  end

  test "IPv4-mapped peers share the limit of their own IPv4 address" do
    email = user().email
    Accounts.request_code(email, nil, {192, 0, 2, 1})
    Accounts.request_code(email, nil, {0, 0, 0, 0, 0, 0xFFFF, 0xC000, 0x0201})
    assert Repo.aggregate("login_codes", :count) == 1
    Accounts.request_code(email, nil, {0, 0, 0, 0, 0, 0xFFFF, 0xC000, 0x0202})
    assert Repo.aggregate("login_codes", :count) == 2
  end

  test "verification requires the original browser and ignores request parameters for identity" do
    admin = user(admin: true)
    request = post(build_conn(), "/login", %{"email" => admin.email})
    code = delivered_code()

    forged = %{
      "code" => code,
      "challenge" => get_session(request, :challenge),
      "admin_id" => admin.id
    }

    assert post(build_conn(), "/login/code", forged).status == 422
    refute Repo.exists?("user_sessions")
    failed = post(recycle(request), "/login/code", %{"code" => "bad-input"})
    refute html_response(failed, 422) =~ "bad-input"
    signed = post(recycle(failed), "/login/code", %{"code" => code})
    assert html_response(get(recycle(signed), "/"), 200) =~ "/admin/knobs"
  end

  test "a throttled resend keeps the current browser challenge only for the same address" do
    user = user()
    request = post(build_conn(), "/login", %{"email" => user.email})
    code = delivered_code()
    repeat = post(recycle(request), "/login", %{"email" => String.upcase(user.email)})
    deliver_mail()
    refute_received {:email, _}

    different = post(recycle(request), "/login", %{"email" => "absent@example.invalid"})
    assert post(recycle(different), "/login/code", %{"code" => code}).status == 422
    assert redirected_to(post(recycle(repeat), "/login/code", %{"code" => code})) == "/"
  end

  test "missing CSRF tokens are rejected on the login and logout forms" do
    for path <- ["/login", "/login/code", "/logout"] do
      conn = put_private(build_conn(), :plug_skip_csrf_protection, false)
      assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn -> post(conn, path, %{}) end
    end
  end
end
