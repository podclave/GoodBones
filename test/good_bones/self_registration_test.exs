defmodule GoodBones.SelfRegistrationTest do
  # `@sign_in_for` in GoodBones.Accounts is the default. These tests pass each choice.
  use GoodBones.DataCase, async: true, group: :sign_in
  import GoodBones.AccountFixtures
  import Phoenix.ConnTest
  alias GoodBones.Accounts
  @endpoint GoodBonesWeb.Endpoint
  @moduletag sign_in_for: Accounts.sign_in_for()
  @new "new@example.invalid"

  test "with :existing_users a request counts toward limits but stores no new address" do
    Accounts.request_code(@new, nil, {192, 0, 2, 1}, :existing_users)
    deliver_mail()
    refute_received {:email, _}

    assert [[nil, nil]] = Repo.query!("SELECT user_id, email FROM login_codes").rows

    refute Repo.exists?("users")
  end

  test "only a valid code creates one ordinary user, and later sign-ins reuse it" do
    challenge = join("  New@Example.invalid ")
    code = delivered_code()
    assert {:error, :invalid_code} = verify(challenge, "wrong")
    other = join("other@example.invalid")
    # Two independent six-digit codes can coincide.
    wrong = if delivered_code() == code, do: "wrong", else: code
    assert {:error, :invalid_code} = verify(other, wrong)
    refute Repo.exists?("users")

    assert {:ok, token} = verify(challenge, code)
    user = Accounts.current_user(token)
    assert %{email: @new, admin: false, enabled: true} = user
    assert {:error, :invalid_code} = verify(challenge, code)
    assert [[nil]] = Repo.query!("SELECT email FROM login_codes WHERE code_hash IS NULL").rows

    advance_minute()
    again = join(@new)
    assert {:ok, token} = verify(again, delivered_code())
    assert Accounts.current_user(token).id == user.id

    # The account can sign in under either policy.
    advance_minute()
    {challenge, code} = request_inline(user)
    assert {:ok, token} = Accounts.verify_code(challenge, code, :existing_users)
    assert Accounts.current_user(token).id == user.id
    assert Repo.aggregate("users", :count) == 1
  end

  test "after a change back to existing users, an earlier code creates no account" do
    challenge = join(@new)
    code = delivered_code()
    assert {:error, :invalid_code} = Accounts.verify_code(challenge, code, :existing_users)
    refute Repo.exists?("users")
    refute Repo.exists?("user_sessions")

    # A refused code is not used up, and an existing user is never affected.
    assert {:ok, _} = verify(challenge, code)
    advance_minute()
    challenge = join(@new)
    assert {:ok, _} = Accounts.verify_code(challenge, delivered_code(), :existing_users)
  end

  test "the browser cannot choose the policy when it submits an earlier code", %{
    sign_in_for: policy
  } do
    challenge = join(@new)
    code = delivered_code()
    forged = if policy == :anyone, do: "existing_users", else: "anyone"
    conn = post(browser(challenge), "/login/code", %{code: code, sign_in_for: forged})

    case policy do
      :existing_users ->
        assert html_response(conn, 422) =~ "Invalid or expired code"
        refute Repo.exists?("users")
        refute Repo.exists?("user_sessions")

      :anyone ->
        assert redirected_to(conn) == "/"
        assert [%{admin: false, email: @new}] = Repo.all(Accounts.User)
    end
  end

  test "existing accounts keep their role, and disabled accounts stay disabled" do
    admin = user(admin: true)
    disabled = user()
    Repo.query!("UPDATE users SET enabled = false WHERE email = $1", [disabled.email])

    challenge = join(admin.email)
    assert {:ok, token} = verify(challenge, delivered_code())
    assert %{admin: true, id: id} = Accounts.current_user(token)
    assert id == admin.id
    join(disabled.email)
    deliver_mail()
    refute_received {:email, _}

    # An address is kept only while no user has it.
    assert [[nil], [nil]] = Repo.query!("SELECT email FROM login_codes").rows

    # An administrator adds the address while a code for it is pending.
    challenge = join(@new)
    code = delivered_code()
    {:ok, _} = Accounts.create_user(@new, admin: true)
    Repo.query!("UPDATE users SET enabled = false WHERE email = $1", [@new])
    assert {:error, :invalid_code} = verify(challenge, code)
    assert :error = Accounts.ensure_enabled(nil, @new)

    assert [[true, false]] =
             Repo.query!("SELECT admin, enabled FROM users WHERE email = $1", [@new]).rows

    # Only the administrator has a session.
    assert Repo.aggregate("user_sessions", :count) == 1
    assert Repo.aggregate("users", :count) == 3
  end

  test "new addresses have the same request and guess limits" do
    first = join(@new)
    delivered_code()
    join(@new)
    deliver_mail()
    refute_received {:email, _}

    advance_minute()
    second = join(@new)
    code = delivered_code()

    for challenge <- [first, second, first, second, first],
        do: assert({:error, :invalid_code} = verify(challenge, "wrong"))

    assert {:error, :invalid_code} = verify(second, code)

    third = join(@new, {192, 0, 2, 1})
    delivered_code()
    for _ <- 1..5, do: verify(third, "wrong")
    last = join(@new, {192, 0, 2, 2})
    assert {:error, :invalid_code} = verify(last, delivered_code())
    refute Repo.exists?("users")
  end

  test "the browser sees the same pages for every kind of address" do
    existing = user()
    disabled = user()
    Repo.query!("UPDATE users SET enabled = false WHERE email = $1", [disabled.email])

    pages =
      for email <- [existing.email, disabled.email, @new, "invalid", nil] do
        conn = browser(join(email))
        page = html_response(get(conn, "/login/code"), 200)
        failed = post(conn, "/login/code", %{"code" => "wrong"})
        {strip(page), strip(html_response(failed, 422))}
      end

    assert [_] = Enum.uniq(pages)
    deliver_mail()
    assert_received {:email, %{to: [{_, first}]}}
    assert_received {:email, %{to: [{_, second}]}}
    refute_received {:email, _}
    assert Enum.sort([first, second]) == Enum.sort([existing.email, @new])
  end

  defp join(email, ip \\ {127, 0, 0, 1}), do: Accounts.request_code(email, nil, ip, :anyone)

  defp verify(challenge, code), do: Accounts.verify_code(challenge, code, :anyone)

  # A browser that already sent its address on the sign-in page.
  defp browser(challenge),
    do: Plug.Test.init_test_session(build_conn(), %{challenge: challenge})

  # Each form has its own CSRF token.
  defp strip(html), do: String.replace(html, ~r/(csrf[^>]*(value|content)=")[^"]*/, "\\1")

  defp advance_minute do
    Repo.query!("UPDATE login_codes SET requested_at = requested_at - interval '61 seconds'")
  end
end
