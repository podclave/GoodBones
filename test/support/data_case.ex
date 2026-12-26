defmodule GoodBones.DataCase do
  @moduledoc """
  Tests with the database sandbox. The sandbox keeps one transaction open for a whole test,
  so the test holds the locks of each sign-in until it ends.

  In production, a request is one transaction with two locks, for its source and its
  address, in sorted order. Two requests in one test break that order: the second takes an
  address while the first still holds the source. Another test that holds the address and
  waits for the source then deadlocks with it. So modules that use the same fixed address
  or several sources have `group: :sign_in`, and do not run at the same time.

  This group does not prove anything about real races. `accounts_concurrency_test.exs` does
  that, with separate connections and real commits.
  """
  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      alias GoodBones.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import GoodBones.DataCase
    end
  end

  @doc "Commit the check row for the ephemeral test key. A normal start does this itself."
  def register_vault_key do
    check = GoodBones.Vault.encrypt!("ephemeral test key")

    Sandbox.unboxed_run(GoodBones.Repo, fn ->
      GoodBones.Repo.delete_all("vault_checks")

      GoodBones.Repo.query!(
        "INSERT INTO vault_checks (ciphertext, state) VALUES ($1, 'active')",
        [check]
      )
    end)
  end

  @doc "Store bytes that the database refuses, such as damaged rows."
  def without_vault_trigger(fun) do
    GoodBones.Repo.query!("SET session_replication_role = replica")
    fun.()
  after
    GoodBones.Repo.query!("SET session_replication_role = DEFAULT")
  end

  @doc "Turn changeset errors into a map of messages, such as `%{name: [\"can't be blank\"]}`."
  def errors_on(changeset),
    do: Ecto.Changeset.traverse_errors(changeset, &GoodBonesWeb.CoreComponents.translate_error/1)

  setup tags do
    setup_sandbox(tags)
    :ok
  end

  def setup_sandbox(tags) do
    owner = Sandbox.start_owner!(GoodBones.Repo, shared: not tags[:async])
    on_exit(fn -> Sandbox.stop_owner(owner) end)
  end
end
