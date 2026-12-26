defmodule GoodBones.BinaryKVConcurrencyTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias GoodBones.{BinaryKV, Repo}

  # These tests need independent transactions with committed data.
  setup do
    key = Ecto.UUID.generate()
    on_exit(fn -> Sandbox.unboxed_run(Repo, fn -> BinaryKV.delete(key) end) end)
    {:ok, key: key}
  end

  test "only one caller claims a key", %{key: key} do
    results =
      1..4
      |> Task.async_stream(
        fn i ->
          value = Integer.to_string(i)
          won = Sandbox.unboxed_run(Repo, fn -> BinaryKV.put_new(key, value) end)
          {value, won}
        end,
        max_concurrency: 4
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert [{winner, true}] = Enum.filter(results, &elem(&1, 1))
    assert Sandbox.unboxed_run(Repo, fn -> BinaryKV.get(key) end) == winner
  end

  test "a sweep skips an expired key being reclaimed on another connection", %{key: key} do
    Sandbox.unboxed_run(Repo, fn ->
      Repo.query!(
        """
        INSERT INTO binary_kv (key, value, expires_at) VALUES ($1, 'old', statement_timestamp())
        """,
        [key]
      )

      Repo.transact(fn ->
        assert BinaryKV.put_new(key, "reclaimed")

        sweep =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn -> BinaryKV.delete_expired(1) end)
          end)

        assert Task.await(sweep) == 0
        {:ok, :done}
      end)

      assert BinaryKV.get(key) == "reclaimed"
    end)
  end
end
