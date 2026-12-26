defmodule GoodBones.KnobTest do
  use GoodBones.DataCase, async: false

  import ExUnit.CaptureLog
  alias GoodBones.{Knob, Secrets, SweepExpiredKeys}
  alias GoodBones.Knob.{Cache, Store}

  import GoodBones.AccountFixtures

  setup do
    start_supervised!(Cache)
    {admin, _} = sign_in(user(admin: true))
    %{admin: admin}
  end

  test "a boolean setting accepts only a boolean" do
    for value <- [true, false], do: assert(Knob.valid_type?(:boolean, value))
    for value <- [nil, "true", 1, :yes], do: refute(Knob.valid_type?(:boolean, value))
  end

  test "only declared names and typed values are accepted", %{admin: admin} do
    for {key, {_, default, _}} <- Knob.declarations() do
      assert Knob.valid?(key, default)
      assert Knob.get(key) == default
    end

    assert_raise KeyError, fn -> Knob.get(:unknown) end
    assert :error = Knob.key("DATABASE_URL")

    for {key, value} <- [
          sweep_seconds: 0,
          sweep_seconds: 86_401,
          sweep_seconds: "2",
          sweep_batch_size: 10_001,
          unknown: 1,
          job_labels: %{" " => "x"},
          job_labels: %{"a" => 1},
          job_labels: %{a: "b"}
        ] do
      assert {:error, :invalid_value} = Knob.set(key, value, actor: admin)
    end

    assert {:error, :unknown_key} = Knob.clear(:unknown, actor: admin)
    assert {:error, :unauthorized} = Knob.set(:sweep_seconds, 5, actor: {:user, "test"})
    assert {:error, :unauthorized} = Knob.clear(:sweep_seconds, [])
    assert Store.history() == []
  end

  test "set and clear affect the next pass, with only metadata on PubSub", %{admin: admin} do
    Phoenix.PubSub.subscribe(GoodBones.PubSub, "knobs")
    assert {:ok, revision} = Knob.set(:sweep_seconds, 17, actor: admin, expected: 0)
    assert_received {:knob_changed, :sweep_seconds, ^revision}
    assert {:snooze, 17} = SweepExpiredKeys.perform(%Oban.Job{})
    assert {:ok, cleared} = Knob.clear(:sweep_seconds, actor: admin, expected: revision)
    assert_received {:knob_changed, :sweep_seconds, ^cleared}
    assert {:snooze, 60} = SweepExpiredKeys.perform(%Oban.Job{})
    assert {^cleared, :default} = Cache.status(:sweep_seconds)
  end

  test "a new batch size applies to the next pass without restarting the worker", %{admin: admin} do
    Repo.query!("""
    INSERT INTO binary_kv (key, value, expires_at)
    VALUES ('older', 'x', now() - interval '2 minutes'), ('newer', 'x', now() - interval '1 minute')
    """)

    assert {:ok, _} = Knob.set(:sweep_batch_size, 1, actor: admin)
    assert {:snooze, 60} = SweepExpiredKeys.perform(%Oban.Job{})
    assert [["newer"]] = Repo.query!("SELECT key FROM binary_kv").rows
    assert {:ok, _} = Knob.clear(:sweep_batch_size, actor: admin)
    assert {:snooze, 60} = SweepExpiredKeys.perform(%Oban.Job{})
    refute Repo.exists?("binary_kv")
  end

  test "replacing and clearing keep each earlier value encrypted for the history", %{admin: admin} do
    value = %{"zone" => "synthetic marker", "blank" => ""}
    Phoenix.PubSub.subscribe(GoodBones.PubSub, "knobs")
    assert {:ok, first} = Knob.set(:job_labels, value, actor: admin)
    assert_received {:knob_changed, :job_labels, ^first}
    assert Knob.get(:job_labels) == value

    [[ref, ciphertext]] =
      Repo.query!(
        """
        SELECT secret_id::text, ciphertext FROM knob_events JOIN secrets ON secrets.id = secret_id
        WHERE knob_events.id = $1
        """,
        [first],
        log: false
      ).rows

    refute ciphertext =~ "synthetic marker"
    assert {:ok, encoded} = Secrets.fetch(ref, "knob:job_labels")
    assert Jason.decode!(encoded) == value
    assert {:error, :unavailable} = Secrets.fetch(ref, "knob:sweep_seconds")

    assert {:ok, second} = Knob.set(:job_labels, %{}, actor: admin)
    assert {:ok, ^encoded} = Secrets.fetch(ref, "knob:job_labels")
    assert {:ok, third} = Knob.clear(:job_labels, actor: admin, expected: second)
    email = admin.email

    assert [
             [^third, "job_labels", "clear", ^email, _],
             [^second, "job_labels", "set", ^email, _],
             [^first, "job_labels", "set", ^email, _]
           ] = Store.history()

    assert [[^third | _]] = Store.history(1)
    assert {:ok, %{from: :default, to: {:set, ^value}}} = Knob.reveal(first, actor: admin)
    assert {:ok, %{from: {:set, ^value}, to: {:set, %{}}}} = Knob.reveal(second, actor: admin)
    assert {:ok, %{from: {:set, %{}}, to: :default}} = Knob.reveal(third, actor: admin)

    # You can still remove one old value for good.
    Secrets.delete(ref)
    assert {:ok, %{from: :default, to: :unavailable}} = Knob.reveal(first, actor: admin)
    assert Knob.get(:job_labels) == %{}
  end

  test "only a live admin session can read old values, and they stay out of logs", %{
    admin: admin
  } do
    marker = "synthetic marker"
    level = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: level) end)

    log =
      capture_log(fn ->
        {:ok, id} = Knob.set(:job_labels, %{"zone" => marker}, actor: admin)
        assert {:ok, change} = Knob.reveal(id, actor: admin)
        refute inspect(change) =~ marker
        assert {:error, :not_found} = Knob.reveal(id + 1, actor: admin)

        {plain, _} = sign_in(user())

        for actor <- [nil, plain, %{plain | admin: true}, user(admin: true)],
            do: assert({:error, :unauthorized} = Knob.reveal(id, actor: actor))

        Repo.delete_all("user_sessions")
        assert {:error, :unauthorized} = Knob.reveal(id, actor: admin)
      end)

    refute log =~ marker
  end

  test "a stale editor and a caller transaction cannot publish or overwrite a committed change",
       %{admin: admin} do
    {:ok, id} = Knob.set(:sweep_seconds, 14, actor: admin)
    Phoenix.PubSub.subscribe(GoodBones.PubSub, "knobs")
    assert {:error, :stale} = Knob.clear(:sweep_seconds, actor: admin, expected: 0)

    assert {:error, :nested_transaction} =
             Repo.transact(fn ->
               Knob.set(:sweep_seconds, 33, actor: admin)
             end)

    refute_received {:knob_changed, _, _}
    assert {:ok, {^id, {:set, 14}}} = Store.read(:sweep_seconds)
    assert Knob.get(:sweep_seconds) == 14
    assert length(Store.history()) == 1
  end

  test "boot, notifications and the periodic check fetch the latest revision even after a missed clear",
       %{admin: admin} do
    # Commit directly to simulate a writer that died before notification.
    {:ok, first} = Store.write(:sweep_seconds, :set, 11, admin, 0)
    assert Knob.get(:sweep_seconds) == 60
    stop_supervised!(Cache)
    cache = start_supervised!(Cache)
    assert Knob.get(:sweep_seconds) == 11
    {:ok, second} = Store.write(:sweep_seconds, :set, 12, admin, first)
    {:ok, third} = Store.write(:sweep_seconds, :set, 13, admin, second)
    send(cache, {:knob_changed, :sweep_seconds, second})
    :sys.get_state(cache)
    assert {^third, :set} = Cache.status(:sweep_seconds)
    assert Knob.get(:sweep_seconds) == 13
    {:ok, cleared} = Store.write(:sweep_seconds, :clear, nil, admin, third)
    send(cache, :tick)
    send(cache, {:knob_changed, :sweep_seconds, second})
    send(cache, {:knob_changed, :unknown, 999})
    :sys.get_state(cache)
    assert {^cleared, :default} = Cache.status(:sweep_seconds)
    assert Knob.get(:sweep_seconds) == 60
  end

  test "a bad replacement keeps the last valid value until a good revision arrives", %{
    admin: admin
  } do
    {:ok, first} = Knob.set(:sweep_batch_size, 55, actor: admin)
    {:ok, second} = Store.write(:sweep_batch_size, :set, 77, admin, first)

    without_vault_trigger(fn ->
      Repo.query!(
        "UPDATE secrets SET ciphertext = $1 WHERE id = (SELECT secret_id FROM knob_events WHERE id=$2)",
        ["broken", second],
        log: false
      )
    end)

    assert capture_log(fn -> Cache.reconcile() end) =~ "Invalid Knob value"
    assert Knob.get(:sweep_batch_size) == 55
    {:ok, _} = Knob.set(:sweep_batch_size, 80, actor: admin)
    assert Knob.get(:sweep_batch_size) == 80
  end
end
