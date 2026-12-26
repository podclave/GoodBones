[
  import_deps: [:ecto, :ecto_sql, :phoenix],
  plugins: [Phoenix.LiveView.HTMLFormatter],
  inputs: [
    "*.{ex,exs}",
    "{config,lib,test,scripts}/**/*.{ex,exs,heex}",
    "priv/repo/migrations/*.exs"
  ]
]
