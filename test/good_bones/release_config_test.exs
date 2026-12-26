defmodule GoodBones.ReleaseConfigTest do
  # Changes the environment of the test VM.
  use ExUnit.Case, async: false

  @required %{
    "DATABASE_URL" =>
      "postgresql://app:secret@db.example.invalid/app?sslmode=disable&channel_binding=require",
    "PHX_HOST" => "app.example.invalid",
    "SECRET_KEY_BASE" => String.duplicate("s", 64),
    "VAULT_KEY_FILE" => "/run/keys/vault",
    "LOGIN_FROM" => "sign-in@example.invalid",
    "CLIENT_IP_SOURCE" => "peer"
  }
  @optional ~w(DATABASE_CA_FILE DNS_CLUSTER_QUERY ECTO_IPV6 POOL_SIZE PORT TRUSTED_PROXIES VAULT_READ_KEY_FILE)

  setup do
    names = Map.keys(@required) ++ @optional
    old = Map.new(names, &{&1, System.get_env(&1)})
    on_exit(fn -> System.put_env(old) end)
    System.put_env(Map.merge(Map.new(names, &{&1, nil}), @required))
  end

  defp config, do: Config.Reader.read!("config/runtime.exs", env: :prod)[:good_bones]

  @tag :tmp_dir
  test "local scripts refuse a release environment before running Mix", %{tmp_dir: dir} do
    File.cp_r!("bin", Path.join(dir, "bin"))

    for script <- ~w(setup resume dev) do
      assert {message, 1} =
               System.cmd(Path.join([dir, "bin", script]), [],
                 env: [{"MIX_ENV", "prod"}],
                 stderr_to_stdout: true
               )

      assert message =~ "needs MIX_ENV=dev"
    end
  end

  @tag :tmp_dir
  test "db.setup refuses a different database or socket", %{tmp_dir: dir} do
    repo = Application.fetch_env!(:good_bones, GoodBones.Repo)
    on_exit(fn -> Application.put_env(:good_bones, GoodBones.Repo, repo) end)

    for override <- [[database: "other"], [socket_dir: dir], [socket: Path.join(dir, "other")]] do
      Application.put_env(:good_bones, GoodBones.Repo, Keyword.merge(repo, override))
      Mix.Task.reenable("db.setup")

      assert_raise Mix.Error, ~r/requires this checkout's local database/, fn ->
        Mix.Task.run("db.setup")
      end
    end
  end

  test "production always verifies the database certificate" do
    assert config()[GoodBones.Repo][:ssl] == true
    System.put_env("DATABASE_CA_FILE", "/run/ca.pem")
    assert config()[GoodBones.Repo][:ssl] == [cacertfile: "/run/ca.pem"]
  end

  test "libpq options in the database URL become Postgrex options" do
    repo = config()[GoodBones.Repo]
    assert repo[:url] == "postgresql://app:secret@db.example.invalid/app"
    assert repo[:channel_binding] == :require
  end

  test "each required variable is named when it is missing or empty" do
    for {name, value} <- @required do
      System.put_env(name, "")
      assert_raise RuntimeError, ~r/Set #{name}\./, &config/0
      System.put_env(name, value)
    end
  end

  test "clustering is off by default" do
    assert config()[:dns_cluster_query] == nil
  end

  @tag :tmp_dir
  test "the node name and the network options come from NODE_IP", %{tmp_dir: dir} do
    script = Path.join(dir, "env.sh")
    File.write!(script, EEx.eval_file("rel/env.sh.eex", assigns: [release: %{name: :good_bones}]))

    run = fn command, env ->
      clean =
        for name <- ~w(NODE_IP FLY_PRIVATE_IP RELEASE_NODE RELEASE_COOKIE DIST_PORT
                             RELEASE_DISTRIBUTION ERL_AFLAGS),
            do: {name, nil}

      print = ~S(. "$1"; echo "$RELEASE_DISTRIBUTION|$RELEASE_NODE|$ERL_AFLAGS")

      System.cmd("sh", ["-c", print, "sh", script],
        env: clean ++ [{"RELEASE_COMMAND", command} | env],
        stderr_to_stdout: true
      )
    end

    ports = "-kernel inet_dist_listen_min 4370 inet_dist_listen_max 4370"
    cookie = {"RELEASE_COOKIE", "test"}

    assert run.("start", []) == {"||\n", 0}

    assert run.("start", [{"NODE_IP", "10.0.0.2"}, cookie]) ==
             {"name|good_bones@10.0.0.2| #{ports}\n", 0}

    assert run.("start", [{"FLY_PRIVATE_IP", "fd00::2"}, cookie]) ==
             {"name|good_bones@fd00::2| -proto_dist inet6_tcp #{ports}\n", 0}

    # A console must not take the port of the running node.
    assert run.("rpc", [{"NODE_IP", "10.0.0.2"}]) == {"name|good_bones@10.0.0.2|\n", 0}
    assert {"Set RELEASE_COOKIE" <> _, 1} = run.("start", [{"NODE_IP", "10.0.0.2"}])
  end
end
