defmodule GoodBones.VaultConcurrencyTest do
  use ExUnit.Case, async: false
  alias Ecto.Adapters.SQL.Sandbox
  alias GoodBones.{Repo, Vault}

  @tag :tmp_dir
  test "two first starts with independent keys cannot both initialize the same database", %{
    tmp_dir: dir
  } do
    Sandbox.unboxed_run(Repo, fn -> Repo.delete_all("vault_checks") end)
    on_exit(&GoodBones.DataCase.register_vault_key/0)

    parent = self()

    tasks =
      for i <- 1..2 do
        path = Path.join(dir, "node-#{i}.key")
        File.write!(path, :crypto.strong_rand_bytes(32))

        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, {:ready, self()})

            receive do
              :start -> Vault.init(bootstrap: {:file, path}) |> elem(0)
            end
          end)
        end)
      end

    for task <- tasks do
      pid = task.pid
      assert_receive {:ready, ^pid}, 2000
    end

    for task <- tasks, do: send(task.pid, :start)
    assert Enum.sort(Task.await_many(tasks)) == [:ok, :stop]
  end
end
