defmodule GoodBones.SchemaTest do
  use GoodBones.DataCase, async: true
  alias GoodBones.VaultNode

  test "application schemas use the shared keys and timestamps" do
    {:ok, modules} = :application.get_key(:good_bones, :modules)

    schemas =
      for module <- modules,
          Code.ensure_loaded?(module) and function_exported?(module, :__schema__, 1),
          module.__schema__(:source) != nil,
          do: module

    assert GoodBones.Accounts.User in schemas

    # An ordered log and a natural key. See "Database" in docs/conventions.md.
    special = %{GoodBones.Accounts.Event => {:id, :id, :id}, GoodBones.Accounts.Session => nil}

    for schema <- schemas do
      key = Map.get(special, schema, {:id, :id, :binary_id})
      assert schema.__schema__(:autogenerate_id) == key, inspect(schema)

      for field <- [:inserted_at, :updated_at], type = schema.__schema__(:type, field) do
        assert type == :utc_datetime_usec, "#{inspect(schema)}.#{field}"
      end
    end
  end

  test "text columns are text, without a length in the type" do
    assert Repo.query!("""
           SELECT table_name, column_name FROM information_schema.columns
           WHERE table_schema = 'public' AND data_type LIKE 'character%'
           """).rows == []
  end

  test "times are timestamptz, and the database can create each UUID key" do
    assert Repo.query!("""
           SELECT table_name, column_name FROM information_schema.columns
           WHERE table_schema = 'public' AND data_type = 'timestamp without time zone'
             AND table_name NOT LIKE 'oban%' AND table_name <> 'schema_migrations'
           """).rows == []

    without_default =
      Repo.query!("""
      SELECT table_name FROM information_schema.columns
      WHERE table_schema = 'public' AND column_name = 'id' AND data_type = 'uuid'
        AND column_default IS DISTINCT FROM 'gen_random_uuid()'
      """).rows

    assert without_default == []
  end

  test "event tables keep their ordered numeric keys" do
    ordered =
      Repo.query!("""
      SELECT table_name FROM information_schema.columns
      WHERE table_schema = 'public' AND column_name = 'id' AND data_type = 'bigint'
      """).rows

    for table <- ~w(account_events knob_events), do: assert([table] in ordered)
  end

  test "concurrent migration runs apply each migration once" do
    name = VaultNode.create_database(to: 0)
    on_exit(fn -> VaultNode.drop_database(name) end)

    versions =
      1..3
      |> Enum.map(fn _ -> Task.async(fn -> VaultNode.migrate(name) end) end)
      |> Task.await_many(60_000)
      |> List.flatten()

    assert versions != []
    assert versions == Enum.uniq(versions)
  end
end
