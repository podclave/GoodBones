defmodule GoodBonesWeb.ConnCase do
  @moduledoc "Tests that need a connection and the database sandbox."
  use ExUnit.CaseTemplate

  using do
    quote do
      @endpoint GoodBonesWeb.Endpoint

      use GoodBonesWeb, :verified_routes
      import Plug.Conn
      import Phoenix.ConnTest
      import GoodBonesWeb.ConnCase
    end
  end

  setup tags do
    GoodBones.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  @doc "Sign in a new ordinary user: `setup :register_and_log_in_user`."
  def register_and_log_in_user(_context) do
    user = GoodBones.AccountFixtures.user()
    %{conn: GoodBones.AccountFixtures.signed_in_conn(user), user: user, scope: user}
  end

  # Manual mode omits both monitors that Oban Web needs. Start just those
  # for the test and leave queues and plugins off.
  def start_oban_dashboard do
    conf = Oban.config()
    start_supervised!({Oban.Met, conf: conf})

    start_supervised!(
      {Oban.Sonar, conf: %{conf | testing: :disabled}, name: Oban.Registry.via(Oban, Oban.Sonar)}
    )
  end
end
