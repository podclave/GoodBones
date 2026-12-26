defmodule GoodBonesWeb.Router do
  use GoodBonesWeb, :router
  import GoodBonesWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {GoodBonesWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_user
  end

  pipeline :user do
    plug :require_user
  end

  pipeline :admin do
    plug :require_admin
  end

  scope "/", GoodBonesWeb do
    pipe_through :browser
    get "/login", SessionController, :new
    post "/login", SessionController, :request_code, log: false
    get "/login/code", SessionController, :code
    post "/login/code", SessionController, :verify, log: false
    post "/logout", SessionController, :delete
  end

  # Pages for any signed-in user. Put most of your routes here.
  scope "/", GoodBonesWeb do
    pipe_through [:browser, :user]
    get "/", PageController, :home

    live_session :user, on_mount: [{GoodBonesWeb.UserAuth, :user}] do
      live "/profile", ProfileLive
    end
  end

  @local_routes Application.compile_env(:good_bones, :local_routes, false)
  scope "/admin", GoodBonesWeb do
    pipe_through [:browser, :admin]

    post "/users/:id/impersonate", UserController, :impersonate

    live_session :admin, on_mount: [{GoodBonesWeb.UserAuth, :admin}] do
      live "/users", UserLive
      live "/knobs", KnobLive
      live "/hot-patches", HotPatchLive

      if @local_routes do
        live "/sweep", SweepLive
      end
    end
  end
end
