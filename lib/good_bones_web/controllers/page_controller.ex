defmodule GoodBonesWeb.PageController do
  use GoodBonesWeb, :controller
  alias GoodBones.Profiles

  def home(conn, _) do
    profile = Profiles.get_profile(conn.assigns.current_user)
    render(conn, :home, profile: profile, local_time: Profiles.local_time(profile))
  end
end
