import Config

config :good_bones, GoodBones.Repo,
  pool: Ecto.Adapters.SQL.Sandbox,
  migration_advisory_lock_retry_interval_ms: 100

config :good_bones, GoodBonesWeb.Endpoint, server: false
config :good_bones, Oban, testing: :manual
config :logger, level: :warning
config :phoenix_live_view, enable_expensive_runtime_checks: true
config :good_bones, GoodBones.Vault, bootstrap: :ephemeral
# Tests that need a cache start it inside their database sandbox.
config :good_bones, :knob_cache, false

config :good_bones, GoodBones.Mailer, adapter: Swoosh.Adapters.Test
