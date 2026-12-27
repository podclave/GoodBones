defmodule GoodBones.MixProject do
  use Mix.Project

  # Floors and tested pairs are in docs/deployment.md. Keep runtime.check and Mix
  # on the same Elixir requirement.
  @elixir "~> 1.19.7 or >= 1.20.5"

  def project do
    check_runtime!()

    [
      app: :good_bones,
      version: "0.1.0",
      elixir: @elixir,
      elixirc_paths: elixirc_paths(Mix.env()),
      listeners: [Phoenix.CodeReloader],
      aliases: aliases(),
      deps: deps()
    ]
  end

  # Minimum OTP versions for the fixes in TLS, the compiler and the term decoder.
  # A newer major version is allowed, but untested.
  @erlang %{27 => [27, 3, 4, 21], 28 => [28, 5, 0, 10], 29 => [29, 2]}

  defp check_runtime! do
    path =
      Path.join([
        List.to_string(:code.root_dir()),
        "releases",
        System.otp_release(),
        "OTP_VERSION"
      ])

    otp = File.read!(path) |> String.trim()

    unless patched?(otp) do
      Mix.raise("Erlang/OTP #{otp} is below the minimum. Install the one in .tool-versions")
    end

    unless Version.match?(System.version(), @elixir) do
      Mix.raise("GoodBones needs Elixir #{@elixir}. Install the one in .tool-versions")
    end

    otp
  end

  # Compare numbers. A build can have a suffix, such as 30.0-rc1.
  defp patched?(otp) do
    version = for part <- String.split(otp, "."), do: part |> Integer.parse() |> elem(0)
    version >= Map.get(@erlang, hd(version), @erlang[27])
  end

  def application do
    [
      mod: {GoodBones.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:phoenix, "~> 1.8.0"},
      {:phoenix_ecto, "~> 4.6"},
      {:phoenix_html, "~> 4.2"},
      {:phoenix_live_view, "~> 1.2.0"},
      {:bandit, "~> 1.6"},
      {:phoenix_live_reload, "~> 1.6", only: :dev},
      {:dns_cluster, "~> 0.3.1"},
      {:jason, "~> 1.4"},
      {:swoosh, "~> 1.19"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, "~> 0.21"},
      {:oban, "~> 2.24.3"},
      {:oban_web, "~> 2.13.4"},
      {:cloak, "~> 1.1"},
      {:plug_crypto, "~> 2.1"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:lazy_html, "~> 0.1.0", only: :test}
    ]
  end

  defp aliases do
    [
      "runtime.check": fn _ ->
        Mix.shell().info("OTP #{check_runtime!()}, Elixir #{System.version()}")
      end,
      setup: ["deps.get", "db.setup", "assets.build"],
      "db.setup": &setup_database/1,
      "assets.build": ["esbuild good_bones"],
      "assets.deploy": ["esbuild good_bones --minify", "phx.digest"],
      test: ["db.setup", "test"]
    ]
  end

  # bin/resume uses dev. The test alias uses the same steps with a separate database.
  defp setup_database(args) do
    unless args == [] and Mix.env() in [:dev, :test],
      do: Mix.raise("Run mix db.setup without arguments in dev or test only")

    Mix.Task.run("app.config")
    repo = Application.fetch_env!(:good_bones, GoodBones.Repo)
    overrides = [:url, :socket, :hostname, :endpoints, :configure, :migration_repo]

    unless Application.fetch_env!(:good_bones, :ecto_repos) == [GoodBones.Repo] and
             repo[:socket_dir] == Path.expand(".local", __DIR__) and repo[:port] == 5432 and
             repo[:database] == "good_bones_#{Mix.env()}" and repo[:username] == "good_bones" and
             Keyword.take(repo, overrides) == [] do
      Mix.raise("db.setup requires this checkout's local database. Check config/config.exs")
    end

    Mix.Task.run("cmd", ["bin/db", "start"])
    Mix.Task.run("ecto.create", ["--quiet"])
    Mix.Task.run("ecto.migrate")
  end
end
