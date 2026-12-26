defmodule GoodBones.SweepExpiredKeys do
  @moduledoc """
  One bounded pass per wakeup, including after an orphaned job is rescued.
  Start it only with `GoodBones.Recurring.ensure_scheduled/2`, which keeps one job.
  """
  use Oban.Worker, queue: :maintenance, max_attempts: 1_000

  alias GoodBones.{BinaryKV, Knob, Repo, RetryPolicy}

  @impl true
  def backoff(job), do: RetryPolicy.seconds(job.attempt)

  @impl true
  def timeout(_job), do: 30_000

  @impl true
  def perform(_job) do
    # A rescued job may still have a live executor. Keep the lock through the delete.
    {:ok, _} =
      Repo.transact(fn ->
        lock =
          Repo.query!("SELECT pg_try_advisory_xact_lock(hashtextextended('sweep:binary_kv', 0))")

        if lock.rows == [[true]], do: BinaryKV.delete_expired(Knob.get(:sweep_batch_size))
        {:ok, :done}
      end)

    {:snooze, Knob.get(:sweep_seconds)}
  end
end
