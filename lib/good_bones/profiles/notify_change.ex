defmodule GoodBones.Profiles.NotifyChange do
  @moduledoc """
  Tell open profile pages about a change after three quiet seconds.
  See `docs/profile-notices.md` for the transaction and retry rules.
  """
  use Oban.Worker, queue: :maintenance, max_attempts: 3

  import Ecto.Query
  alias GoodBones.Accounts.User
  alias GoodBones.Profiles.Profile
  alias GoodBones.Repo

  @delay_seconds 3

  def subscribe(%User{id: id}), do: Phoenix.PubSub.subscribe(GoodBones.PubSub, topic(id))

  defp topic(user_id), do: "profile:" <> user_id

  @doc "Call inside the transaction that just wrote and locked this profile."
  def schedule!(profile_id) do
    args = %{"profile_id" => profile_id}
    due = DateTime.add(DateTime.utc_now(), @delay_seconds)

    # Postgres rechecks the condition if Oban claims the job during the update.
    # Once claimed, that job can finish or fail independently of the next save.
    {count, _} = Repo.update_all(pending(args), set: [state: "scheduled", scheduled_at: due])
    if count == 0, do: Oban.insert!(new(args, scheduled_at: due))

    :ok
  end

  defp pending(args) do
    from j in Oban.Job,
      where: j.worker == ^Oban.Worker.to_string(__MODULE__) and fragment("? @> ?", j.args, ^args),
      where: j.state in ["scheduled", "available"] and is_nil(j.attempted_at)
  end

  @impl true
  def timeout(_job), do: 10_000

  @impl true
  def perform(%Oban.Job{args: %{"profile_id" => id} = args, scheduled_at: due}) do
    # A stager may have seen the old deadline just before a save moved it.
    if DateTime.after?(due, DateTime.utc_now()) do
      {:snooze, @delay_seconds}
    else
      # A retry must not announce a new burst while its own job is still pending.
      query =
        from p in Profile,
          where: p.id == ^id and not exists(subquery(pending(args))),
          select: {p.user_id, p.updated_at}

      case Repo.one(query) do
        nil ->
          :ok

        {owner, stamp} ->
          Phoenix.PubSub.broadcast(GoodBones.PubSub, topic(owner), {:profile_changed, stamp})
      end
    end
  end
end
