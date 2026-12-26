defmodule GoodBones.AccountsTest do
  use GoodBones.DataCase, async: true, group: :sign_in
  import GoodBones.AccountFixtures
  import ExUnit.CaptureLog
  alias GoodBones.{Accounts, Knob}
  alias GoodBones.Accounts.Cleanup

  @secrets "SELECT challenge_hash IS NOT NULL, code_hash IS NOT NULL FROM login_codes"

  test "provisioning normalizes addresses and never promotes the first or a duplicate user" do
    assert {:ok, account} = Accounts.create_user("  First@Example.invalid ")
    assert account.email == "first@example.invalid"
    refute account.admin
    assert {:error, _} = Accounts.create_user(account.email, admin: true)
    assert {:error, _} = Accounts.create_user("invalid")
    {signed_in, _} = sign_in(account)
    refute signed_in.admin

    assert {:error, :unauthorized} =
             Knob.set(:sweep_seconds, 1, actor: %{signed_in | admin: true})

    assert {:error, :unauthorized} = Knob.clear(:sweep_seconds, actor: {:admin, signed_in.id})
  end

  test "only the requesting browser can redeem the code, and only once" do
    user = user()
    challenge = Accounts.request_code("  " <> String.upcase(user.email) <> " ")
    refute_received {:email, _}
    deliver_mail()
    assert_receive {:email, mail}
    assert mail.to == [{"", user.email}]
    [code] = Regex.run(~r/\b[0-9]{6}\b/, mail.text_body)

    assert [[challenge_hash, code_hash]] =
             Repo.query!("SELECT challenge_hash, code_hash FROM login_codes").rows

    assert byte_size(code_hash) == 32
    assert challenge_hash == :crypto.hash(:sha256, challenge)
    assert {:error, :invalid_code} = Accounts.verify_code(nil, code)
    other = Accounts.request_code("absent@example.invalid", nil, {127, 0, 0, 1}, :existing_users)
    assert {:error, :invalid_code} = Accounts.verify_code(other, code)
    assert {:ok, token} = Accounts.verify_code(challenge, code)
    assert {:error, :invalid_code} = Accounts.verify_code(challenge, code)
    assert Accounts.current_user(token).id == user.id

    assert [[nil, nil, 0]] =
             Repo.query!(
               "SELECT challenge_hash, code_hash, failures FROM login_codes WHERE user_id IS NOT NULL"
             ).rows

    assert [[token_hash]] = Repo.query!("SELECT token_hash FROM user_sessions").rows
    assert token_hash == :crypto.hash(:sha256, token)
    refute Accounts.current_user(token_hash)
    deliver_mail()
    refute_received {:email, _}
  end

  test "five failed attempts, including malformed input, block further guesses" do
    challenge = Accounts.request_code(user().email)
    code = delivered_code()
    wrong = if code == "000000", do: "000001", else: "000000"

    for guess <- [nil, %{}, "", wrong, wrong] do
      assert {:error, :invalid_code} = Accounts.verify_code(challenge, guess)
    end

    assert {:error, :invalid_code} = Accounts.verify_code(challenge, code)
    assert [[5]] = Repo.query!("SELECT failures FROM login_codes").rows
    refute Repo.exists?("user_sessions")
  end

  test "resending keeps other codes valid and use does not reset the source and address limit" do
    user = user()
    first = Accounts.request_code(user.email)
    first_code = delivered_code()
    Accounts.request_code(String.upcase(user.email))
    deliver_mail()
    refute_received {:email, _}

    advance_minute()
    second = Accounts.request_code(user.email)
    second_code = delivered_code()
    assert {:ok, _} = Accounts.verify_code(first, first_code)
    assert {:ok, _} = Accounts.verify_code(second, second_code)

    advance_minute()
    Accounts.request_code(user.email)
    delivered_code()
    advance_minute()
    Accounts.request_code(user.email)
    deliver_mail()
    refute_received {:email, _}

    other = Accounts.request_code(user.email, nil, {192, 0, 2, 1})
    assert {:ok, _} = Accounts.verify_code(other, delivered_code())

    Repo.query!("UPDATE login_codes SET requested_at = now() - interval '16 minutes'")
    Accounts.request_code(user.email)
    deliver_mail()
    assert_received {:email, _}
  end

  test "cleanup clears an unused code after 15 minutes and forgets the counts after a day" do
    Accounts.request_code(user().email)
    delivered_code()
    Repo.query!("UPDATE login_codes SET requested_at = now() - interval '14 minutes'")
    assert :ok = Cleanup.perform(%Oban.Job{})
    assert [[true, true]] = Repo.query!(@secrets).rows
    Repo.query!("UPDATE login_codes SET requested_at = now() - interval '15 minutes'")
    assert :ok = Cleanup.perform(%Oban.Job{})
    assert [[false, false]] = Repo.query!(@secrets).rows
    Repo.query!("UPDATE login_codes SET requested_at = now() - interval '1 day'")
    assert :ok = Cleanup.perform(%Oban.Job{})
    refute Repo.exists?("login_codes")
  end

  test "daily limits stop slow mail floods for one source and for one address" do
    user = user()

    send = fn ip ->
      Repo.query!("UPDATE login_codes SET requested_at = requested_at - interval '16 minutes'")
      log = capture_log(fn -> Accounts.request_code(user.email, nil, ip) end)
      deliver_mail()

      receive do
        {:email, _} -> :sent
      after
        0 -> refused(log, user)
      end
    end

    for n <- 1..3, _ <- 1..10, do: assert(send.({192, 0, 2, n}) == :sent)
    assert send.({192, 0, 2, 1}) == :refused
    assert send.({192, 0, 2, 9}) == :refused

    # Other addresses still work, up to the limit of the source.
    other = user()
    Accounts.request_code(other.email, nil, {192, 0, 2, 1})
    assert is_binary(delivered_code())
  end

  test "a source has a daily limit for all addresses together" do
    source = {192, 0, 2, 1}
    Accounts.request_code("first@example.invalid", nil, source)

    Repo.query!("""
    INSERT INTO login_codes (source_hash, address_hash, requested_at)
    SELECT source_hash, sha256(n::text::bytea), now() - interval '20 minutes'
    FROM login_codes, generate_series(1, 98) n
    """)

    Accounts.request_code("a@example.invalid", nil, source)
    log = capture_log(fn -> Accounts.request_code("b@example.invalid", nil, source) end)
    assert log =~ "request limit reached"
    assert Repo.aggregate("login_codes", :count) == 100
  end

  test "daily limits stop slow guessing for one source and for one address" do
    user = user()
    challenge = Accounts.request_code(user.email)
    code = delivered_code()

    failures = fn same_source, count ->
      Repo.query!("DELETE FROM login_codes WHERE requested_at < now()")

      Repo.query!(
        """
        INSERT INTO login_codes (source_hash, address_hash, failures, requested_at)
        SELECT CASE WHEN $1 THEN source_hash ELSE 'other' END, address_hash, $2,
          now() - interval '11 minutes' FROM login_codes
        """,
        [same_source, count]
      )
    end

    for {same_source, count} <- [{true, 10}, {false, 30}] do
      failures.(same_source, count)
      log = capture_log(fn -> assert {:error, _} = Accounts.verify_code(challenge, code) end)
      assert log =~ "too many wrong codes"
      refute log =~ user.email
    end

    failures.(false, 29)
    assert {:ok, _} = Accounts.verify_code(challenge, code)
  end

  test "guesses are shared across resends, with room for a different source to sign in" do
    user = user()
    first = Accounts.request_code(user.email)
    delivered_code()
    advance_minute()
    second = Accounts.request_code(user.email)
    code = delivered_code()

    for challenge <- [first, second, first, second, first] do
      assert {:error, :invalid_code} = Accounts.verify_code(challenge, "wrong")
    end

    assert {:error, :invalid_code} = Accounts.verify_code(second, code)
    owner = Accounts.request_code(user.email, nil, {192, 0, 2, 1})
    assert {:ok, _} = Accounts.verify_code(owner, delivered_code())
  end

  test "different sources still share a per-account ceiling on guesses" do
    user = user()

    for n <- 1..2 do
      challenge = Accounts.request_code(user.email, nil, {192, 0, 2, n})
      delivered_code()

      for _ <- 1..5 do
        assert {:error, :invalid_code} = Accounts.verify_code(challenge, "wrong")
      end
    end

    next = Accounts.request_code(user.email)
    assert {:error, :invalid_code} = Accounts.verify_code(next, delivered_code())
    assert [[10]] = Repo.query!("SELECT sum(failures) FROM login_codes").rows
  end

  test "stale jobs and disabled users receive no mail" do
    Accounts.request_code(user().email)
    Repo.query!("UPDATE login_codes SET requested_at = now() - interval '10 minutes'")
    second = user()
    Accounts.request_code(second.email)
    Repo.query!("UPDATE users SET enabled=false WHERE email=$1", [second.email])
    assert %{success: 2} = deliver_mail()
    refute_received {:email, _}
  end

  test "an expired code or disabled account cannot start a session" do
    user = user()
    challenge = Accounts.request_code(user.email)
    code = delivered_code()
    Repo.query!("UPDATE login_codes SET requested_at = now() - interval '10 minutes'")
    assert {:error, :invalid_code} = Accounts.verify_code(challenge, code)
    second = Accounts.request_code(user.email)
    next_code = delivered_code()
    Repo.update_all("users", set: [enabled: false])
    assert {:error, :invalid_code} = Accounts.verify_code(second, next_code)
    advance_minute()
    Accounts.request_code(user.email)
    deliver_mail()
    refute_received {:email, _}
    refute Repo.exists?("user_sessions")
  end

  test "failed mail invalidates only that request without logging the adapter payload" do
    user = user()
    first = Accounts.request_code(user.email)
    code = delivered_code()
    advance_minute()
    Swoosh.Adapters.Test.fail_next_delivery({:failed, "synthetic failure detail"})
    Accounts.request_code(user.email)
    log = capture_log(fn -> deliver_mail() end)
    assert log =~ "Sign-in email delivery failed"
    refute log =~ "synthetic failure detail"
    refute log =~ user.email

    assert [[nil, nil]] =
             Repo.query!(
               "SELECT challenge_hash, code_hash FROM login_codes WHERE requested_at = now()"
             ).rows

    assert {:ok, _} = Accounts.verify_code(first, code)
    refute_received {:email, _}
  end

  test "disabled, expired and revoked sessions lose access including at the Knob transaction" do
    admin = user(admin: true)
    {actor, token} = sign_in(admin)
    assert Accounts.admin?(actor)
    Repo.update_all("users", set: [enabled: false])
    refute Accounts.current_user(token)
    assert {:error, :unauthorized} = Knob.set(:sweep_batch_size, 1, actor: actor)
    Repo.update_all("users", set: [enabled: true])
    Repo.query!("UPDATE user_sessions SET expires_at = now()")
    refute Accounts.current_user(token)
    assert {:error, :unauthorized} = Knob.clear(:sweep_batch_size, actor: actor)

    advance_minute()
    {next, token} = sign_in(admin)
    assert :ok = Accounts.revoke_session(token)
    refute Accounts.current_user(token)
    assert {:error, :unauthorized} = Knob.clear(:sweep_batch_size, actor: next)
    refute Repo.exists?("knob_events")
  end

  test "a console can clear the limits of one address and leave the others alone" do
    [blocked, other] = [user(), user()]
    old = Accounts.request_code(blocked.email)
    old_code = delivered_code()
    pending = Accounts.request_code(other.email)
    pending_code = delivered_code()
    assert {:error, _} = Accounts.verify_code(pending, "wrong")
    Repo.query!("UPDATE login_codes SET failures = 30 WHERE failures = 0")
    assert {:error, _} = Accounts.verify_code(old, old_code)

    log =
      capture_log(fn ->
        assert :ok = Accounts.clear_sign_in_limits(" #{String.upcase(blocked.email)} ")
      end)

    refute log =~ blocked.email
    assert [[1]] = Repo.query!("SELECT failures FROM login_codes").rows
    assert {:error, _} = Accounts.verify_code(old, old_code)
    assert {_, _} = sign_in(blocked)
    assert {:ok, _} = Accounts.verify_code(pending, pending_code)

    assert :ok = Accounts.clear_sign_in_limits("unknown@example.invalid")

    for bad <- [nil, "", "no-at-sign", "%"],
        do: assert({:error, :invalid_address} = Accounts.clear_sign_in_limits(bad))

    assert Repo.aggregate("login_codes", :count) == 2
  end

  defp refused(log, user) do
    assert log =~ "request limit reached"
    refute log =~ user.email
    :refused
  end

  defp advance_minute do
    Repo.query!("UPDATE login_codes SET requested_at = requested_at - interval '61 seconds'")
  end
end
