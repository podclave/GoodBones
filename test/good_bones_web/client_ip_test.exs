defmodule GoodBonesWeb.ClientIPTest do
  # Changes the settings of the whole VM.
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  import Plug.Test
  alias GoodBonesWeb.ClientIP

  setup do
    on_exit(&ClientIP.configure!/0)
    :persistent_term.erase({ClientIP, :warned})
    :ok
  end

  defp ip(peer, headers) do
    conn = %{conn(:get, "/") | remote_ip: peer}

    conn =
      Enum.reduce(headers, conn, fn {k, v}, c -> %{c | req_headers: c.req_headers ++ [{k, v}]} end)

    ClientIP.call(conn, ClientIP.init([])).remote_ip
  end

  test "without a proxy setting, a header changes nothing" do
    for config <- [[], [source: "peer", trusted_proxies: "10.0.0.0/8"]] do
      ClientIP.configure!(config)
      assert ip({10, 0, 0, 1}, [{"x-forwarded-for", "192.0.2.1"}]) == {10, 0, 0, 1}
    end
  end

  test "only a trusted peer can name the client, and other peers are logged once" do
    ClientIP.configure!(source: "fly-client-ip", trusted_proxies: "172.16.0.0/12, fd00::/8")
    header = [{"fly-client-ip", "192.0.2.1"}]
    assert ip({172, 31, 255, 255}, header) == {192, 0, 2, 1}
    # The same peer, as a dual-stack listener reports it.
    assert ip({0, 0, 0, 0, 0, 0xFFFF, 0xAC10, 5}, header) == {192, 0, 2, 1}

    assert ip({0xFD12, 0, 0, 0, 0, 0, 0, 1}, [{"fly-client-ip", "2001:db8::1"}]) ==
             {0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}

    log =
      capture_log(fn ->
        for peer <- [{172, 32, 0, 1}, {0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}],
            do: assert(ip(peer, header) == peer)
      end)

    assert length(String.split(log, "not in TRUSTED_PROXIES")) == 2
  end

  test "positions count from the end, over repeated headers, and bad values keep the peer" do
    peer = {10, 0, 0, 9}
    forged = [{"x-forwarded-for", "203.0.113.9, 192.0.2.7"}, {"x-forwarded-for", "192.0.2.8"}]

    ClientIP.configure!(source: "x-forwarded-for:-1", trusted_proxies: "10.0.0.9")
    assert ip(peer, forged) == {192, 0, 2, 8}
    ClientIP.configure!(source: "x-forwarded-for:-2", trusted_proxies: "10.0.0.9")
    assert ip(peer, forged) == {192, 0, 2, 7}

    for value <- ["192.0.2.1", "unknown, x", "", "192.0.2.1:80, 10.0.0.1"],
        do: assert(ip(peer, [{"x-forwarded-for", value}]) == peer)

    assert ip(peer, []) == peer
  end

  test "a wrong setting stops the start" do
    for config <- [
          [source: "x-forwarded-for"],
          [source: "x-forwarded-for", trusted_proxies: "0.0.0.0/0"],
          [source: "x-forwarded-for", trusted_proxies: "10.0.0.0/33"],
          [source: "x-forwarded-for", trusted_proxies: "proxy.example"],
          [source: "x-forwarded-for:0", trusted_proxies: "10.0.0.1"],
          [source: "X-Forwarded-For", trusted_proxies: "10.0.0.1"]
        ],
        do: assert_raise(RuntimeError, fn -> ClientIP.configure!(config) end)
  end

  test "the endpoint applies it before the application" do
    ClientIP.configure!(source: "fly-client-ip", trusted_proxies: "10.0.0.0/8")

    conn =
      conn(:get, "/login")
      |> Map.put(:remote_ip, {10, 1, 1, 1})
      |> Plug.Conn.put_req_header("fly-client-ip", "192.0.2.4")
      |> GoodBonesWeb.Endpoint.call([])

    assert conn.status == 200
    assert conn.remote_ip == {192, 0, 2, 4}
  end
end
