defmodule GoodBones.Accounts.Cleanup do
  @moduledoc """
  Remove sign-in data that no longer has a use. Cron runs it each minute. It does not
  depend on `GoodBones.Recurring`, so you can remove that example without harm here.
  """
  use Oban.Worker, queue: :maintenance, max_attempts: 1
  import Ecto.Query
  alias GoodBones.Accounts.{LoginCode, Session}
  alias GoodBones.Repo

  @impl true
  def timeout(_job), do: 30_000

  @impl true
  def perform(_job) do
    LoginCode.prune()
    Repo.delete_all(from(s in Session, where: s.expires_at <= fragment("now()")), log: false)
    :ok
  end
end
