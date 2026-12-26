defmodule GoodBones.ProfilesConcurrencyTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GoodBones.{AccountFixtures, Profiles, Repo}
  alias GoodBones.Profiles.NotifyChange

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    user = AccountFixtures.user()

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        if id = Profiles.get_profile(user).id, do: Repo.delete_all(exclude(jobs(id), :order_by))
        Repo.delete!(user)
        Repo.delete_all(from e in GoodBones.Accounts.Event, where: e.target_id == ^user.id)
      end)
    end)

    %{user: user}
  end

  test "concurrent first saves commit one profile and one notice", %{user: user} do
    results =
      1..6
      |> Enum.map(fn n ->
        concurrent(fn -> Profiles.update_profile(user, %{"display_name" => "Name #{n}"}) end)
      end)
      |> Task.await_many()

    saved = Profiles.get_profile(user)
    assert Enum.all?(results, &match?({:ok, _}, &1))
    assert [saved.id] == results |> Enum.map(fn {:ok, row} -> row.id end) |> Enum.uniq()
    assert [%{state: "scheduled"}] = Repo.all(jobs(saved.id))
  end

  test "saves during a run commit one follow-up before that run ends", %{user: user} do
    :ok = NotifyChange.subscribe(user)
    {:ok, first} = Profiles.update_profile(user, %{display_name: "First"})
    job = Repo.one!(jobs(first.id))
    make_due(job)

    parent = self()
    key = make_ref()
    on_exit(fn -> :telemetry.detach(key) end)

    worker =
      concurrent(fn ->
        event = [:good_bones, :repo, :query]
        :ok = :telemetry.attach(key, event, &__MODULE__.pause/4, {self(), parent})
        drain()
      end)

    assert_receive :read, 2_000
    assert Repo.reload!(job).state == "executing"
    {:ok, _} = Profiles.update_profile(user, %{display_name: "Second"})
    {:ok, last} = Profiles.update_profile(user, %{display_name: "Last"})
    assert [_, %{state: "scheduled"} = next] = Repo.all(jobs(first.id))

    send(worker.pid, :finish)
    assert %{success: 1} = Task.await(worker)
    assert_received {:profile_changed, stamp}
    assert stamp == first.updated_at
    make_due(next)
    assert %{success: 1} = drain()
    assert_received {:profile_changed, stamp}
    assert stamp == last.updated_at
  end

  test "a failed enqueue rolls the profile write back", %{user: user} do
    Repo.transact(fn ->
      Repo.query!("LOCK TABLE oban_jobs IN SHARE MODE")

      task =
        concurrent(fn ->
          assert_raise Postgrex.Error, fn ->
            with_lock_timeout(fn -> Profiles.update_profile(user, %{display_name: "Blocked"}) end)
          end
        end)

      assert %Postgrex.Error{postgres: %{code: :lock_not_available}} = Task.await(task)
      {:ok, :done}
    end)

    assert is_nil(Profiles.get_profile(user).id)
  end

  test "a worker failure leaves its retry independent of the next save", %{user: user} do
    :ok = NotifyChange.subscribe(user)
    {:ok, first} = Profiles.update_profile(user, %{display_name: "First"})
    job = Repo.one!(jobs(first.id))
    make_due(job)

    Repo.transact(fn ->
      Repo.query!("LOCK TABLE profiles IN ACCESS EXCLUSIVE MODE")
      worker = concurrent(fn -> with_lock_timeout(&drain/0) end)
      assert %{failure: 1} = Task.await(worker)
      {:ok, :done}
    end)

    retry = Repo.reload!(job)
    assert retry.state == "retryable"
    # Once Oban stages a retry it looks available again, but it has run before.
    available = make_due(retry)
    {:ok, last} = Profiles.update_profile(user, %{display_name: "Last"})
    assert [^available, next] = Repo.all(jobs(first.id))
    assert %{success: 1} = drain()
    refute_received {:profile_changed, _}
    make_due(next)
    assert %{success: 1} = drain()
    assert_received {:profile_changed, stamp}
    assert stamp == last.updated_at
  end

  # Stop only this worker, after Postgres returned the old revision.
  def pause(_, _, %{source: "profiles"}, {worker, parent}) when worker == self() do
    send(parent, :read)

    receive do
      :finish -> :ok
    after
      5_000 -> :timeout
    end
  end

  def pause(_, _, _, _), do: :ok

  defp with_lock_timeout(fun) do
    Repo.query!("SET lock_timeout = '100ms'")
    fun.()
  after
    Repo.query!("RESET lock_timeout")
  end

  defp concurrent(fun), do: Task.async(fn -> Sandbox.unboxed_run(Repo, fun) end)

  defp jobs(id) do
    from j in Oban.Job,
      where:
        j.worker == ^Oban.Worker.to_string(NotifyChange) and j.args == ^%{"profile_id" => id},
      order_by: j.id
  end

  # Only drain the jobs that this test commits.
  defp drain, do: Oban.drain_queue(queue: :profile_test)

  defp make_due(job) do
    changes = [state: "available", scheduled_at: DateTime.utc_now(), queue: "profile_test"]
    Repo.update!(Ecto.Changeset.change(job, changes))
  end
end
