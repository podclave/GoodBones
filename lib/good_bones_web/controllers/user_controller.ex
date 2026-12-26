defmodule GoodBonesWeb.UserController do
  use GoodBonesWeb, :controller
  alias GoodBones.Accounts
  alias GoodBonesWeb.UserAuth

  # A form post, not a live event, because it must replace the session cookie.
  def impersonate(conn, _) do
    case Accounts.impersonate(get_session(conn, :user_token), conn.path_params["id"]) do
      {:ok, token} -> conn |> UserAuth.replace_session(token) |> redirect(to: ~p"/")
      {:error, :forbidden} -> send_resp(conn, 403, "Forbidden")
    end
  end
end
