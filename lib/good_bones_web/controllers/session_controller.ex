defmodule GoodBonesWeb.SessionController do
  use GoodBonesWeb, :controller
  alias GoodBones.Accounts
  alias GoodBonesWeb.UserAuth

  plug :signed_out_only when action in [:new, :request_code, :code, :verify]

  defp signed_out_only(conn, _) do
    if conn.assigns.current_user, do: conn |> redirect(to: ~p"/") |> halt(), else: conn
  end

  def new(conn, _), do: render(conn, :new)

  def request_code(conn, params) do
    challenge =
      Accounts.request_code(params["email"], get_session(conn, :challenge), conn.remote_ip)

    conn |> put_session(:challenge, challenge) |> redirect(to: ~p"/login/code")
  end

  def code(conn, _) do
    if get_session(conn, :challenge),
      do: render(conn, :code, invalid: false),
      else: redirect(conn, to: ~p"/login")
  end

  def verify(conn, params) do
    case Accounts.verify_code(get_session(conn, :challenge), params["code"]) do
      {:ok, token} -> conn |> UserAuth.login(token) |> redirect(to: ~p"/")
      {:error, :invalid_code} -> conn |> put_status(422) |> render(:code, invalid: true)
    end
  end

  def delete(conn, _), do: UserAuth.logout(conn)
end
