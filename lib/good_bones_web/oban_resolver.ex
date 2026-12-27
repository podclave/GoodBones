defmodule GoodBonesWeb.ObanResolver do
  @moduledoc "Admins can inspect jobs and queues in Oban Web."
  @behaviour Oban.Web.Resolver

  # Some components write directly, without the parent LiveView's session
  # check or the session lock that GoodBones requires for admin writes.
  @impl true
  def resolve_access(_user), do: :read_only
end
