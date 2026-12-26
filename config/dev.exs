import Config

config :good_bones, GoodBonesWeb.Endpoint,
  code_reloader: true,
  debug_errors: true,
  watchers: [esbuild: {Esbuild, :install_and_run, [:good_bones, ~w(--watch)]}],
  live_reload: [
    patterns: [~r"priv/static/assets/.*\.(js|css)$"E, ~r"lib/good_bones_web/.*\.(ex|heex)$"E]
  ]

config :phoenix, :stacktrace_depth, 20
config :phoenix_live_view, :debug_heex_annotations, true

config :good_bones, GoodBones.Vault,
  bootstrap: {:local, Path.expand("../.local/vault.key", __DIR__)}

config :good_bones, GoodBones.Mailer, adapter: Swoosh.Adapters.Local
