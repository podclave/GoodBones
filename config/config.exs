import Config

config :good_bones,
  ecto_repos: [GoodBones.Repo],
  generators: [binary_id: true, timestamp_type: :utc_datetime_usec]

# Defaults for new migrations. See docs/conventions.md. A migration that depends
# on one of them changes its meaning if you change the default later.
config :good_bones, GoodBones.Repo,
  migration_primary_key: [
    name: :id,
    type: :binary_id,
    default: {:fragment, "gen_random_uuid()"}
  ],
  migration_foreign_key: [type: :binary_id],
  migration_timestamps: [type: :timestamptz],
  migration_lock: :pg_advisory_lock

# Generators give each new record an owner and pass `current_user` to its context.
# Use `--no-scope` for records that all users share.
config :good_bones, :scopes,
  user: [
    default: true,
    module: GoodBones.Accounts.User,
    assign_key: :current_user,
    access_path: [:id],
    schema_key: :user_id,
    schema_type: :binary_id,
    schema_table: :users,
    test_data_fixture: GoodBones.AccountFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

config :good_bones, GoodBonesWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: GoodBonesWeb.ErrorHTML, json: GoodBonesWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: GoodBones.PubSub,
  live_view: [signing_salt: "live-view"]

config :good_bones, Oban,
  repo: GoodBones.Repo,
  queues: [maintenance: 1, mail: 2],
  cron: [
    crontab: [
      {"* * * * *", GoodBones.Accounts.Cleanup},
      {"* * * * *", GoodBones.Recurring}
    ]
  ],
  lifeline: [rescue_after: {5, :minutes}],
  pruner: [max_age: {1, :day}]

config :esbuild,
  version: "0.25.5",
  good_bones: [
    args: ~w(js/app.js css/app.css --bundle --target=es2022 --outdir=../priv/static/assets),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

config :phoenix, :json_library, Jason
config :phoenix, :filter_parameters, ~w(password email code token secret source)
config :swoosh, api_client: false, local: config_env() == :dev

if config_env() in [:dev, :test] do
  config :good_bones, GoodBones.Repo,
    socket_dir: Path.expand("../.local", __DIR__),
    port: 5432,
    username: "good_bones",
    database: "good_bones_#{config_env()}"

  config :good_bones, :login_from, "sign-in@example.invalid"
  config :good_bones, :local_routes, true
  config :good_bones, :kickoff, config_env() == :dev
end

import_config "#{config_env()}.exs"
