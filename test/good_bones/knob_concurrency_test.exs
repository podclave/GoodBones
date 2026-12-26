defmodule GoodBones.KnobConcurrencyTest do
  use ExUnit.Case, async: false
  import GoodBones.AccountFixtures
  alias Ecto.Adapters.SQL.Sandbox
  alias GoodBones.{Accounts, Repo}
  alias GoodBones.Knob.Store

  test "a reader sees the committed event and ciphertext throughout replacement" do
    admin = Sandbox.unboxed_run(Repo, fn -> user(admin: true) end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.query!(
          "DELETE FROM secrets WHERE id IN (SELECT secret_id FROM knob_events WHERE actor_id=$1)",
          [Ecto.UUID.dump!(admin.id)]
        )

        Repo.query!("DELETE FROM knob_events WHERE actor_id=$1", [Ecto.UUID.dump!(admin.id)])
        Repo.delete!(admin, log: false)
        Repo.delete_all("account_events")
      end)
    end)

    Sandbox.unboxed_run(Repo, fn ->
      {challenge, code} = request_inline(admin)
      {:ok, token} = Accounts.verify_code(challenge, code)
      actor = Accounts.current_user(token)
      {:ok, first} = Store.write(:sweep_seconds, :set, 30, actor, 0)

      {:ok, second} =
        Repo.transact(fn ->
          {:ok, next} = Store.write(:sweep_seconds, :set, 45, actor, first)

          # Hold the replacement open while the other connection reads.
          reader =
            Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> Store.read(:sweep_seconds) end) end)

          assert {:ok, {^first, {:set, 30}}} = Task.await(reader)
          {:ok, next}
        end)

      assert {:ok, {^second, {:set, 45}}} = Store.read(:sweep_seconds)
    end)
  end
end
