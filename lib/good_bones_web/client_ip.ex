defmodule GoodBonesWeb.ClientIP do
  @moduledoc """
  Set `conn.remote_ip` from a header, but only if one of our own proxies sent the
  request. Sign-in limits use this address.

  `:source` is `peer` (the default, no proxy), or a header name. `x-forwarded-for:-2`
  takes the second address from the end. Without a number it takes the last one, which
  the nearest proxy added. Clients can write the earlier ones. `:trusted_proxies` is a
  comma-separated list of addresses or CIDR ranges. See `docs/deployment.md`.
  """
  @behaviour Plug
  require Logger

  @doc "Check the settings once at startup, so that a mistake stops the node."
  def configure!(config \\ Application.get_env(:good_bones, __MODULE__, [])) do
    :persistent_term.put(__MODULE__, parse!(config[:source] || "peer", config[:trusted_proxies]))
  end

  defp parse!("peer", _), do: :peer

  defp parse!(source, proxies) do
    {header, position} =
      case Regex.run(~r/\A([a-z][a-z0-9-]*)(?::(-[1-9]))?\z/, source) do
        [_, header] -> {header, -1}
        [_, header, position] -> {header, String.to_integer(position)}
        nil -> raise "CLIENT_IP_SOURCE needs peer, or a header such as x-forwarded-for:-1"
      end

    ranges = for text <- String.split(proxies || "", [",", " "], trim: true), do: range!(text)
    if ranges == [], do: raise("Set TRUSTED_PROXIES to the addresses of your own proxy")
    {header, position, ranges}
  end

  defp range!(text) do
    {address, prefix} =
      case String.split(text, "/") do
        [address] -> {address, nil}
        [address, prefix] -> {address, prefix}
        _ -> {"", nil}
      end

    with {:ok, ip} <- :inet.parse_strict_address(String.to_charlist(address)),
         bits = bits(ip),
         {length, ""} when length in 1..bit_size(bits)//1 <-
           Integer.parse(prefix || "#{bit_size(bits)}") do
      {bit_size(bits), length, bits}
    else
      _ -> raise "TRUSTED_PROXIES needs addresses or CIDR ranges, not #{inspect(text)}"
    end
  end

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _) do
    with {header, position, ranges} <- :persistent_term.get(__MODULE__, :peer),
         [_ | _] = values <- Plug.Conn.get_req_header(conn, header) do
      if trusted?(conn.remote_ip, ranges) do
        %{conn | remote_ip: address(values, position) || conn.remote_ip}
      else
        warn_once(header, conn.remote_ip)
        conn
      end
    else
      _ -> conn
    end
  end

  defp address(values, position) do
    with text when is_binary(text) <-
           values |> Enum.join(",") |> String.split(",") |> Enum.at(position),
         {:ok, ip} <-
           text |> String.trim() |> String.to_charlist() |> :inet.parse_strict_address() do
      ip
    else
      _ -> nil
    end
  end

  defp trusted?(ip, ranges) do
    bits = bits(ip)

    Enum.any?(ranges, fn {size, length, network} ->
      size == bit_size(bits) and
        prefix(bits, length) == prefix(network, length)
    end)
  end

  defp prefix(bits, length) do
    <<head::bitstring-size(^length), _::bitstring>> = bits
    head
  end

  # A dual-stack listener reports an IPv4 peer as an IPv4-mapped IPv6 address.
  defp bits({0, 0, 0, 0, 0, 0xFFFF, a, b}), do: <<a::16, b::16>>
  defp bits({a, b, c, d}), do: <<a, b, c, d>>
  defp bits(ip), do: for(part <- Tuple.to_list(ip), into: <<>>, do: <<part::16>>)

  # One line is enough to find a wrong setting. A client could repeat it at will.
  defp warn_once(header, peer) do
    unless :persistent_term.get({__MODULE__, :warned}, false) do
      :persistent_term.put({__MODULE__, :warned}, true)

      Logger.warning(
        "Ignored #{header} from #{:inet.ntoa(peer)}, which is not in TRUSTED_PROXIES"
      )
    end
  end
end
