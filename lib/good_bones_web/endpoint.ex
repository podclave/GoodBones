defmodule GoodBonesWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :good_bones

  @session_options [
    store: :cookie,
    key: "_good_bones_session",
    signing_salt: "session",
    encryption_salt: "encrypted session",
    secure: Mix.env() == :prod,
    same_site: "Lax",
    # As long as a session in GoodBones.Accounts. The server still decides when it ends.
    max_age: 14 * 24 * 60 * 60
  ]

  socket "/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session_options]]

  # First, so that probes need no session and add no log lines.
  plug GoodBonesWeb.Health

  plug Plug.Static, at: "/", from: :good_bones, only: GoodBonesWeb.static_paths()

  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket
    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :good_bones
  end

  plug GoodBonesWeb.ClientIP
  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]

  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    json_decoder: Phoenix.json_library()

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options
  plug GoodBonesWeb.Router
end
