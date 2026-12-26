defmodule GoodBones.AccountsConcurrencyTest do
  use ExUnit.Case, async: false
  import GoodBones.AccountFixtures
  alias Ecto.Adapters.SQL.Sandbox
  alias GoodBones.{Accounts, Repo}

  # These tests commit. Leave no account events behind for the others.
  setup do
    on_exit(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.delete_all("account_events") end) end)
  end

  test "concurrent submissions on separate connections issue exactly one session" do
    user = Sandbox.unboxed_run(Repo, fn -> user() end)
    on_exit(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.delete!(user, log: false) end) end)
    {challenge, code} = Sandbox.unboxed_run(Repo, fn -> request_inline(user) end)

    assert [{:error, :invalid_code}, {:ok, _}] =
             race(fn -> Accounts.verify_code(challenge, code) end)

    assert [[1]] =
             Sandbox.unboxed_run(Repo, fn ->
               Repo.query!("SELECT count(*) FROM user_sessions WHERE user_id=$1", [
                 Ecto.UUID.dump!(user.id)
               ]).rows
             end)
  end

  test "two concurrent requests can enter or leave impersonation only once per token" do
    {admin, target, original} =
      Sandbox.unboxed_run(Repo, fn ->
        admin = user(admin: true)
        {challenge, code} = request_inline(admin)
        {:ok, token} = Accounts.verify_code(challenge, code)
        {admin, user(), token}
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete!(admin, log: false)
        Repo.delete!(target, log: false)
      end)
    end)

    assert [{:error, :forbidden}, {:ok, switched}] =
             race(fn -> Accounts.impersonate(original, target.id) end)

    assert [:signed_out, {:restored, restored}] = race(fn -> Accounts.logout(switched) end)

    Sandbox.unboxed_run(Repo, fn ->
      refute Accounts.current_user(original)
      refute Accounts.current_user(switched)
      assert Accounts.current_user(restored).id == admin.id

      assert [["impersonation_start"], ["impersonation_return"]] =
               Repo.query!(
                 "SELECT action FROM account_events WHERE actor_id=$1 ORDER BY id",
                 [Ecto.UUID.dump!(admin.id)]
               ).rows
    end)
  end

  test "two admins who disable each other cannot both succeed" do
    admins =
      Sandbox.unboxed_run(Repo, fn ->
        for _ <- 1..2 do
          admin = user(admin: true)
          {challenge, code} = request_inline(admin)
          {:ok, token} = Accounts.verify_code(challenge, code)
          Accounts.current_user(token)
        end
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        for admin <- admins, do: Repo.delete!(admin, log: false)
      end)
    end)

    [one, two] = admins

    assert [{:error, :unauthorized}, {:ok, [_]}] =
             race_all([
               fn -> Accounts.Admin.disable(one, two.id) end,
               fn -> Accounts.Admin.disable(two, one.id) end
             ])

    Sandbox.unboxed_run(Repo, fn ->
      assert Enum.count(admins, &Repo.reload!(&1).enabled) == 1
    end)
  end

  test "disable also ends a session that a sign-in creates at the same moment" do
    {admin, target} =
      Sandbox.unboxed_run(Repo, fn ->
        admin = user(admin: true)
        {challenge, code} = request_inline(admin)
        {:ok, token} = Accounts.verify_code(challenge, code)
        {Accounts.current_user(token), user()}
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        for user <- [admin, target], do: Repo.delete!(user, log: false)
      end)
    end)

    parent = self()

    sign_in =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact(fn ->
            {:ok, _} = Accounts.ensure_enabled(Ecto.UUID.dump!(target.id), nil)
            expires = DateTime.add(DateTime.utc_now(), 60)
            session = %Accounts.Session{token_hash: "race", user_id: target.id}
            Repo.insert!(%{session | expires_at: expires}, log: false)
            send(parent, :open)
            receive do: (:commit -> {:ok, nil})
          end)
        end)
      end)

    assert_receive :open, 2000

    disable =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn -> Accounts.Admin.disable(admin, target.id) end)
      end)

    refute Task.yield(disable, 200)
    send(sign_in.pid, :commit)
    Task.await(sign_in)
    assert {:ok, ["race"]} = Task.await(disable)
  end

  # Sign-out and impersonation once locked the session before the user, and disabling locks
  # the user first. Stop the disable between its two locks to force that moment.
  for action <- [:logout, :impersonate] do
    test "disabling an admin during their own #{action} does not deadlock" do
      {actor, victim, token, target} =
        Sandbox.unboxed_run(Repo, fn ->
          [{actor, _}, {victim, token}] =
            for _ <- 1..2 do
              {challenge, code} = request_inline(user(admin: true))
              {:ok, token} = Accounts.verify_code(challenge, code)
              {Accounts.current_user(token), token}
            end

          {actor, victim, token, user()}
        end)

      parent = self()
      handler = "pause-#{unquote(action)}"

      on_exit(fn ->
        :telemetry.detach(handler)

        Sandbox.unboxed_run(Repo, fn ->
          for user <- [actor, victim, target], do: Repo.delete!(user, log: false)
        end)
      end)

      :telemetry.attach(
        handler,
        [:good_bones, :repo, :query],
        fn _, _, %{query: query}, _ ->
          if Process.get(:pause) && query =~ ~r/FROM "users".*FOR UPDATE/s do
            Process.delete(:pause)
            send(parent, :user_locked)
            receive do: (:go -> :ok)
          end
        end,
        nil
      )

      disable =
        Task.async(fn ->
          Process.put(:pause, true)
          Sandbox.unboxed_run(Repo, fn -> Accounts.Admin.disable(actor, victim.id) end)
        end)

      assert_receive :user_locked, 2000

      other =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            case unquote(action) do
              :logout -> Accounts.logout(token)
              :impersonate -> Accounts.impersonate(token, target.id)
            end
          end)
        end)

      wait_for_lock()
      send(disable.pid, :go)
      assert {:ok, [_]} = Task.await(disable)
      expected = %{logout: :signed_out, impersonate: {:error, :forbidden}}
      assert Task.await(other) == expected[unquote(action)]
      Sandbox.unboxed_run(Repo, fn -> refute Accounts.current_user(token) end)
    end
  end

  # Each request takes one lock for its source and one for its address, in sorted order.
  test "requests that share sources and addresses do not deadlock" do
    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        for t <- ~w(login_codes oban_jobs), do: Repo.delete_all(t)
      end)
    end)

    requests =
      for n <- 1..3, name <- ~w(a b c) do
        fn -> Accounts.request_code("#{name}@example.invalid", nil, {192, 0, 2, n}) end
      end

    for _ <- 1..15 do
      results = requests |> Enum.shuffle() |> race_all()
      assert length(results) == 9
    end
  end

  test "clearing the limits of an address waits for an open request" do
    user = Sandbox.unboxed_run(Repo, fn -> user() end)
    on_exit(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.delete!(user, log: false) end) end)
    parent = self()

    request =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact(fn ->
            request_inline(user)
            send(parent, :open)
            receive do: (:commit -> {:ok, nil})
          end)
        end)
      end)

    assert_receive :open, 2000

    clear =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn -> Accounts.clear_sign_in_limits(user.email) end)
      end)

    refute Task.yield(clear, 200)
    send(request.pid, :commit)
    Task.await(request)
    assert :ok = Task.await(clear)
    refute Sandbox.unboxed_run(Repo, fn -> Repo.exists?("login_codes") end)
  end

  test "concurrent codes for one new address create one user" do
    email = "race-#{Ecto.UUID.generate()}@example.invalid"

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.query!("DELETE FROM users WHERE email = $1", [email])
        Repo.query!("DELETE FROM login_codes")
      end)
    end)

    codes =
      Sandbox.unboxed_run(Repo, fn ->
        for n <- 1..3, do: request_inline(%{email: email}, {192, 0, 2, n}, :anyone)
      end)

    # Two submissions of each code, beside an administrator who adds the address.
    submit =
      for {challenge, code} <- codes ++ codes,
          do: fn -> Accounts.verify_code(challenge, code, :anyone) end

    results = race_all([fn -> Accounts.create_user(email) end | submit])
    sessions = for {:ok, token} when is_binary(token) <- results, do: token
    assert length(sessions) == 3
    assert Enum.count(results, &(&1 == {:error, :invalid_code})) == 3

    Sandbox.unboxed_run(Repo, fn ->
      assert [_] = sessions |> Enum.map(&Accounts.current_user(&1).id) |> Enum.uniq()

      assert [[1, false]] =
               Repo.query!("SELECT count(*), bool_or(admin) FROM users WHERE email = $1", [
                 email
               ]).rows
    end)
  end

  defp wait_for_lock(tries \\ 200) do
    [[waiting]] =
      Sandbox.unboxed_run(Repo, fn ->
        Repo.query!("""
        SELECT count(*) FROM pg_stat_activity
        WHERE datname = current_database() AND wait_event_type = 'Lock'
        """).rows
      end)

    cond do
      waiting > 0 -> :ok
      tries == 0 -> flunk("no transaction waits for a lock")
      true -> Process.sleep(10) && wait_for_lock(tries - 1)
    end
  end

  defp race(fun), do: race_all([fun, fun])

  defp race_all(funs) do
    parent = self()

    tasks =
      for fun <- funs do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, :ready)

            receive do
              :go -> fun.()
            end
          end)
        end)
      end

    for _ <- tasks, do: assert_receive(:ready, 2000)
    for task <- tasks, do: send(task.pid, :go)
    Enum.sort(Task.await_many(tasks))
  end
end
