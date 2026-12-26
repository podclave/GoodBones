defmodule GoodBonesWeb.Health do
  @moduledoc """
  `/livez` shows that the web server answers. `/readyz` also needs the database.
  Restart a node only for `/livez`. A restart does not repair a database.
  """
  @behaviour Plug
  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{request_path: "/livez"} = conn, _), do: reply(conn, 200, "ok")

  def call(%{request_path: "/readyz"} = conn, _) do
    case GoodBones.Repo.query("SELECT 1", [], timeout: 1_000, log: false) do
      {:ok, _} -> reply(conn, 200, "ok")
      {:error, _} -> reply(conn, 503, "database unavailable")
    end
  end

  def call(conn, _), do: conn

  defp reply(conn, status, body) do
    conn
    |> put_resp_content_type("text/plain")
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(status, body)
    |> halt()
  end
end
