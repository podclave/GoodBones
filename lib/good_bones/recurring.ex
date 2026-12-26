defmodule GoodBones.Recurring do
  @moduledoc """
  Keep one job for each recurring worker. Seed it on startup and repair it from cron.
  The job snoozes itself after each pass, so it stays the same row.
  """
  use Oban.Worker, queue: :maintenance, max_attempts: 1_000

  import Ecto.Query
  alias GoodBones.{Repo, RetryPolicy, SweepExpiredKeys}

  @workers [SweepExpiredKeys]

  @impl true
  def backoff(job), do: RetryPolicy.seconds(job.attempt)

  @impl true
  def timeout(_job), do: 30_000

  @impl true
  def perform(_job), do: kickoff()

  def kickoff do
    Enum.each(@workers, &ensure_scheduled/1)
    :ok
  end

  @doc """
  Return the worker's one unfinished job. Create it if there is none, restore its
  retry allowance, and cancel extra jobs. `:wake` also makes a sleeping job due now.
  """
  def ensure_scheduled(worker, mode \\ :repair)
      when worker in @workers and mode in [:repair, :wake] do
    name = Oban.Worker.to_string(worker)
    states = Enum.map(Oban.Job.unique_states(:incomplete), &Atom.to_string/1)
    allowance = worker.__opts__()[:max_attempts]

    {:ok, job} =
      Repo.transact(fn ->
        # Serialize kickoff, repair and manual wakeups on all nodes.
        Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [name])

        current =
          Repo.all(
            from j in Oban.Job,
              where: j.worker == ^name and j.state in ^states,
              order_by: [desc: j.state == "executing", asc: j.id],
              lock: "FOR UPDATE"
          )

        case current do
          [] ->
            Oban.insert(worker.new(%{}))

          [job | extra] ->
            # Another writer can insert a job directly. Let an executing one finish.
            ids = for j <- extra, j.state != "executing", do: j.id
            if ids != [], do: Oban.cancel_all_jobs(from j in Oban.Job, where: j.id in ^ids)

            if job.max_attempts - job.attempt < allowance do
              Repo.update_all(from(j in Oban.Job, where: j.id == ^job.id),
                set: [max_attempts: job.attempt + allowance]
              )
            end

            if mode == :wake and job.state == "scheduled", do: Oban.retry_job(job)
            {:ok, Repo.get!(Oban.Job, job.id)}
        end
      end)

    job
  end
end
