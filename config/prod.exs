import Config

# `mix assets.deploy` writes this file. Its names contain a digest of the content.
config :good_bones, GoodBonesWeb.Endpoint,
  cache_static_manifest: "priv/static/cache_manifest.json",
  # Redirect HTTP to HTTPS and send HSTS. The proxy says how the client connected.
  # Health checks reach the node directly over HTTP.
  force_ssl: [
    rewrite_on: [:x_forwarded_proto],
    exclude: [hosts: ["localhost", "127.0.0.1"], paths: ["/livez", "/readyz"]]
  ]
