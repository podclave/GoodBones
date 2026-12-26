defmodule GoodBones.RecurringTest do
  use GoodBones.DataCase, async: false

  alias GoodBones.{Accounts, Recurring, SweepExpiredKeys}

  test "kickoff and a repair pulse leave a healthy snoozing job in place" do
    assert :ok = Recurring.kickoff()
    assert %{snoozed: 1} = Oban.drain_queue(queue: :maintenance)
    assert [job] = Repo.all(Oban.Job)
    assert job.state == "scheduled"
    assert job.meta["snoozed"] == 1
    assert job.attempt == 0
    assert job.max_attempts == 1_000
    assert :ok = Recurring.perform(%Oban.Job{})
    assert [^job] = Repo.all(Oban.Job)
  end

  test "repair restores retry allowance without resetting the delay or attempts" do
    job = Recurring.ensure_scheduled(SweepExpiredKeys)
    next = DateTime.utc_now() |> DateTime.add(120)

    Repo.update_all(Oban.Job,
      set: [state: "retryable", attempt: 99, max_attempts: 100, scheduled_at: next]
    )

    repaired = Recurring.ensure_scheduled(SweepExpiredKeys, :wake)
    assert repaired.id == job.id
    assert repaired.attempt == 99
    assert repaired.max_attempts == 1_099
    assert repaired.state == "retryable"
    assert DateTime.compare(repaired.scheduled_at, next) == :eq
  end

  test "a discarded job is replaced, an executing one is never woken or replaced" do
    job = Recurring.ensure_scheduled(SweepExpiredKeys)
    Repo.update_all(Oban.Job, set: [state: "discarded"])
    other = Recurring.ensure_scheduled(SweepExpiredKeys)
    refute other.id == job.id
    Repo.update!(Ecto.Changeset.change(other, state: "executing"))
    assert Recurring.ensure_scheduled(SweepExpiredKeys, :wake).state == "executing"
  end

  test "repair cancels extra jobs from a direct insert, but not an executing one" do
    first = Oban.insert!(SweepExpiredKeys.new(%{}))
    second = Oban.insert!(SweepExpiredKeys.new(%{}))
    third = Oban.insert!(SweepExpiredKeys.new(%{}))
    Repo.update!(Ecto.Changeset.change(second, state: "executing"))

    assert Recurring.ensure_scheduled(SweepExpiredKeys).id == second.id
    assert Repo.reload!(first).state == "cancelled"
    assert Repo.reload!(second).state == "executing"
    assert Repo.reload!(third).state == "cancelled"
  end

  test "each worker stops well before the lifeline can rescue its job" do
    {5, :minutes} = Application.fetch_env!(:good_bones, Oban)[:lifeline][:rescue_after]

    for worker <- [Recurring, SweepExpiredKeys, Accounts.Cleanup, Accounts.LoginCode],
        do: assert(worker.timeout(%Oban.Job{}) <= 150_000)
  end

  test "delay grows linearly on hard failures with a five minute ceiling" do
    for worker <- [Recurring, SweepExpiredKeys] do
      delays =
        for n <- [1, 2, 3, 999],
            do: worker.backoff(%Oban.Job{attempt: n, meta: %{"snoozed" => 5000}})

      assert delays == [5, 10, 15, 300]
    end
  end
end
