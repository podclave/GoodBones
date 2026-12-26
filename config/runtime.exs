import Config

if config_env() in [:dev, :test] do
  # Local sessions last for one server process.
  port = System.get_env("PORT", "4000") |> String.to_integer()

  # One exact origin for an HTTPS preview or tunnel, in development only.
  preview =
    case config_env() == :dev && System.get_env("DEV_ORIGIN") do
      unset when unset in [false, nil, ""] ->
        []

      origin ->
        unless origin =~ ~r/\Ahttps?:\/\/[a-z0-9.-]+(:[0-9]+)?\z/,
          do: raise("DEV_ORIGIN needs one exact origin, such as https://preview.example.invalid")

        [origin]
    end

  config :good_bones, GoodBonesWeb.Endpoint,
    url: [host: "localhost", port: port],
    http: [ip: {127, 0, 0, 1}, port: port],
    check_origin: ["//localhost:#{port}", "//127.0.0.1:#{port}"] ++ preview,
    secret_key_base: Base.encode64(:crypto.strong_rand_bytes(64))
end

if config_env() == :prod do
  optional = fn name ->
    case System.get_env(name) do
      "" -> nil
      value -> value
    end
  end

  required = fn name -> optional.(name) || raise("Set #{name}. See docs/deployment.md.") end
  database_ca = optional.("DATABASE_CA_FILE")

  # Debug logs contain query parameters, such as email addresses.
  config :logger, level: :info

  # Hosts often add these libpq options, but Ecto passes them on as plain text.
  uri = URI.parse(required.("DATABASE_URL"))
  {libpq, query} = Map.split(URI.decode_query(uri.query || ""), ["sslmode", "channel_binding"])
  uri = %{uri | query: if(query != %{}, do: URI.encode_query(query))}

  # Always verify the server certificate, whatever `sslmode` says.
  config :good_bones, GoodBones.Repo,
    url: URI.to_string(uri),
    channel_binding: if(libpq["channel_binding"] == "require", do: :require, else: :prefer),
    ssl: if(database_ca, do: [cacertfile: database_ca], else: true),
    socket_options: if(optional.("ECTO_IPV6") in ["true", "1"], do: [:inet6], else: []),
    pool_size: String.to_integer(optional.("POOL_SIZE") || "10")

  config :good_bones, GoodBonesWeb.Endpoint,
    server: true,
    url: [scheme: "https", host: required.("PHX_HOST"), port: 443],
    http: [ip: {0, 0, 0, 0, 0, 0, 0, 0}, port: String.to_integer(optional.("PORT") || "4000")],
    secret_key_base: required.("SECRET_KEY_BASE")

  # Behind a proxy, all users would otherwise share one sign-in limit. Say which
  # address to use, even if there is no proxy.
  config :good_bones, GoodBonesWeb.ClientIP,
    source: required.("CLIENT_IP_SOURCE"),
    trusted_proxies: optional.("TRUSTED_PROXIES")

  config :good_bones, GoodBones.Vault,
    bootstrap: {:file, required.("VAULT_KEY_FILE")},
    read_key: optional.("VAULT_READ_KEY_FILE")

  config :good_bones, :login_from, required.("LOGIN_FROM")
  config :good_bones, :dns_cluster_query, optional.("DNS_CLUSTER_QUERY")
end
