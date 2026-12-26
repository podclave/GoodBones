defmodule GoodBones.RecurringConcurrencyTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias GoodBones.{Recurring, Repo, SweepExpiredKeys}

  test "parallel seeds commit one id across independent connections" do
    jobs =
      1..4
      |> Task.async_stream(
        fn _ ->
          Sandbox.unboxed_run(Repo, fn -> Recurring.ensure_scheduled(SweepExpiredKeys).id end)
        end,
        max_concurrency: 4
      )
      |> Enum.map(fn {:ok, id} -> id end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.query!("DELETE FROM oban_jobs WHERE id = ANY($1)", [Enum.uniq(jobs)])
      end)
    end)

    assert [id] = Enum.uniq(jobs)
    assert is_integer(id)
  end

  test "an overlapping execution does no work while the first still owns the lock" do
    Sandbox.unboxed_run(Repo, fn ->
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended('sweep:binary_kv', 0))")

        concurrent =
          Task.async(fn ->
            :ok = Sandbox.checkout(Repo)
            Repo.query!("INSERT INTO binary_kv (key,value,expires_at) VALUES ('stale','x',now())")
            assert {:snooze, 60} = SweepExpiredKeys.perform(%Oban.Job{})
            Repo.query!("SELECT key FROM binary_kv WHERE key='stale'").rows
          end)

        assert Task.await(concurrent) == [["stale"]]
        {:ok, :done}
      end)
    end)
  end
end
