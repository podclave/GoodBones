defmodule GoodBonesWeb.UserAuth do
  @moduledoc "Session cookies and access checks for browser requests and connected views."
  use GoodBonesWeb, :verified_routes
  import Plug.Conn
  import Phoenix.Controller
  alias GoodBones.Accounts
  alias Phoenix.LiveView

  def fetch_user(conn, _) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> assign(:current_user, Accounts.current_user(get_session(conn, :user_token)))
  end

  def login(conn, token) do
    if old = get_session(conn, :user_token), do: Accounts.revoke_session(old)
    replace_session(conn, token)
  end

  def logout(conn) do
    case Accounts.logout(get_session(conn, :user_token)) do
      {:restored, token} -> conn |> replace_session(token) |> redirect(to: ~p"/")
      :signed_out -> conn |> renew() |> redirect(to: ~p"/login")
    end
  end

  # An identity change already rotated the server token in its transaction.
  def replace_session(conn, token) do
    socket_id = socket_id(:crypto.hash(:sha256, token))
    conn |> renew() |> put_session(:user_token, token) |> put_session(:live_socket_id, socket_id)
  end

  defp socket_id(token_hash), do: "sessions:" <> Base.url_encode64(token_hash)

  @doc "Close the live pages of sessions that ended, given their token hashes."
  def disconnect(token_hashes) do
    for hash <- token_hashes,
        do: GoodBonesWeb.Endpoint.broadcast(socket_id(hash), "disconnect", %{})

    :ok
  end

  defp renew(conn) do
    if socket_id = get_session(conn, :live_socket_id) do
      GoodBonesWeb.Endpoint.broadcast(socket_id, "disconnect", %{})
    end

    Plug.CSRFProtection.delete_csrf_token()
    conn |> configure_session(renew: true) |> clear_session()
  end

  @doc "Let only a signed-in user continue. Any role is accepted."
  def require_user(conn, _) do
    if conn.assigns.current_user,
      do: conn,
      else: conn |> redirect(to: ~p"/login") |> halt()
  end

  def require_admin(conn, _) do
    case conn.assigns.current_user do
      %{admin: true} -> conn
      nil -> conn |> redirect(to: ~p"/login") |> halt()
      _ -> conn |> send_resp(403, "Forbidden") |> halt()
    end
  end

  # An open page can outlive its access. Check again before each of these.
  @stages [:handle_params, :handle_event, :handle_info, :handle_async]

  @doc """
  Assign `current_user` in a LiveView. Use `:user` for each signed-in user and `:admin`
  for admins only. A lost session, role or impersonation ends the open page.
  """
  def on_mount(role, _, session, socket) when role in [:user, :admin] do
    user = Accounts.current_user(session["user_token"])

    if user && (role == :user or user.admin) do
      socket = Phoenix.Component.assign(socket, :current_user, user)
      {:cont, Enum.reduce(@stages, socket, &attach(&2, role, &1))}
    else
      leave(socket)
    end
  rescue
    # A mount crash report can include the raw token from the socket session.
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> leave(socket)
  end

  # LiveView keeps these callbacks for the life of the page. Remote captures
  # resolve the current module on each call, including after a hot patch.
  defp attach(socket, role, stage) do
    hook =
      case {role, stage} do
        {:user, :handle_info} -> &__MODULE__.check_user/2
        {:user, _} -> &__MODULE__.check_user/3
        {:admin, :handle_info} -> &__MODULE__.check_admin/2
        {:admin, _} -> &__MODULE__.check_admin/3
      end

    LiveView.attach_hook(socket, role, stage, hook)
  end

  @doc false
  def check_user(_, socket), do: recheck(socket, :user)

  @doc false
  def check_user(_, _, socket), do: recheck(socket, :user)

  @doc false
  def check_admin(_, socket), do: recheck(socket, :admin)

  @doc false
  def check_admin(_, _, socket), do: recheck(socket, :admin)

  defp recheck(socket, role) do
    user = socket.assigns.current_user
    allowed? = if role == :admin, do: Accounts.admin?(user), else: Accounts.current?(user)
    if allowed?, do: {:cont, socket}, else: leave(socket)
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> leave(socket)
  end

  defp leave(socket), do: {:halt, LiveView.redirect(socket, to: ~p"/")}
end
