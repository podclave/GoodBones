defmodule GoodBonesWeb.HealthTest do
  use GoodBones.DataCase, async: true
  import Plug.Test

  defp get(path), do: GoodBonesWeb.Endpoint.call(conn(:get, path), [])

  test "both checks answer without a session" do
    for path <- ["/livez", "/readyz"] do
      conn = get(path)
      assert {conn.status, conn.resp_body} == {200, "ok"}
      assert Plug.Conn.get_resp_header(conn, "set-cookie") == []
    end
  end

  @tag :capture_log
  test "without a database, the node is alive but not ready" do
    # No server listens on this port.
    options = [name: nil, port: 1, pool: DBConnection.ConnectionPool, pool_size: 1]
    {:ok, pid} = GoodBones.Repo.start_link(options)
    GoodBones.Repo.put_dynamic_repo(pid)

    assert get("/livez").status == 200
    assert get("/readyz").status == 503
  end
end
