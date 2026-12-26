defmodule GoodBones.VaultRotationTest do
  use GoodBones.VaultCase, async: true

  test "a rolling rotation keeps every secret readable and proves the old key unused", ctx do
    %{a: a, b: b, db: db} = ctx
    old = seed(db, a, 7)
    assert %{a: "active"} = states(ctx)

    n1 = up(db, [a])
    n2 = up(db, [a])
    actor = call(n1, VaultNode, :actor, [])
    assert {:ok, _} = call(n1, VaultNode, :set_knob, [actor, 30])
    all_readable([n1, n2], old)

    # Stage. Both nodes can read the next key, and both still write with A.
    n1 = restart(n1, db, [a, b])
    assert %{a: "active", b: "staged"} = states(ctx)
    # A node that has not been staged can still restart.
    n2 = restart(n2, db, [a])
    n2 = restart(n2, db, [a, b])

    # Flip one node. Each node reads what the other one writes.
    n1 = restart(n1, db, [b, a])
    assert %{a: "active", b: "active"} = states(ctx)
    from_b = call(n1, Secrets, :create!, ["new", "p"])
    from_a = call(n2, Secrets, :create!, ["late", "p"])
    both = Map.merge(old, %{from_b => {"p", "new"}, from_a => {"p", "late"}})
    all_readable([n1, n2], both)
    assert {:ok, _} = call(n1, VaultNode, :set_knob, [actor, 45])
    assert 45 == call(n2, VaultNode, :read_knob, [])
    assert {:ok, _} = call(n2, VaultNode, :set_knob, [actor, 50])
    assert 50 == call(n1, VaultNode, :read_knob, [])

    # A node that cannot read both keys may not start. A staged one still may.
    refused(db, [[a], [b]])
    n2 = restart(n2, db, [a, b])
    n2 = restart(n2, db, [b, a])

    # Bounded batches. Retirement is refused until the proof is complete. The ten rows
    # include two Knob values, one of them only in the history.
    ids = ids(ctx)
    assert %{remaining: 10} = call(n1, Rotation, :status, [])
    assert {:ok, 4} = call(n1, Rotation, :reencrypt, [4])
    assert {:error, {:remaining, 6}} = call(n1, Rotation, :retire, [ids.a])
    assert {:ok, 6} = call(n2, Rotation, :reencrypt, [100])
    assert {:ok, 0} = call(n1, Rotation, :reencrypt, [100])
    all_readable([n1, n2], both)
    assert 50 == call(n2, VaultNode, :read_knob, [])

    assert {:error, :key_in_use} = call(n1, Rotation, :retire, [ids.b])
    assert {:error, :unknown_key} = call(n1, Rotation, :retire, ["unknown"])
    assert {:ok, :retired} = call(n1, Rotation, :retire, [ids.a])
    assert %{a: "retired", b: "active"} = states(ctx)

    # A node can restart before its configuration drops the old key, and after.
    n1 = restart(n1, db, [b, a])
    n2 = restart(n2, db, [b])
    all_readable([n1, n2], both)
    assert 50 == call(n2, VaultNode, :read_knob, [])
    refused(db, [[a], [a, b]])

    # The next rotation uses the same steps.
    n1 = restart(n1, db, [b, ctx.c])
    assert %{a: "retired", b: "active", c: "staged"} = states(ctx)
    all_readable([n1, n2], both)
  end

  test "Knob writes on both nodes continue during re-encryption", ctx do
    %{a: a, b: b, db: db} = ctx
    old = seed(db, a, 40)
    n1 = up(db, [a, b])
    n2 = up(db, [b, a])
    actor = call(n1, VaultNode, :actor, [])

    writers =
      for {vm, base} <- [{n1, 1_000}, {n2, 2_000}] do
        Task.async(fn ->
          for i <- 1..60,
              do: assert({:ok, _} = call(vm, VaultNode, :set_knob, [actor, base + i]))
        end)
      end

    moved =
      for _ <- 1..60 do
        {:ok, count} = call(n2, Rotation, :reencrypt, [3])
        count
      end

    Task.await_many(writers, 30_000)
    assert Enum.sum(moved) >= 40

    # One last value under the old key, then the drain.
    assert {:ok, _} = call(n1, VaultNode, :set_knob, [actor, 77])
    assert {:ok, last} = call(n2, Rotation, :reencrypt, [1_000])
    assert last > 0
    assert {:ok, 0} = call(n2, Rotation, :reencrypt, [1_000])
    assert {:ok, :retired} = call(n2, Rotation, :retire, [ids(ctx).a])
    assert 77 == call(n2, VaultNode, :read_knob, [])
    all_readable([n1, n2], old)

    # The history keeps each of the 121 Knob values, now under the new key.
    assert map_size(dump(db).secrets) == 161

    # A node that was never flipped keeps reading, but the database refuses its writes.
    assert {:refused, :check_violation} = call(n1, VaultNode, :create, ["stale", "p"])
    assert {:error, :unavailable} = call(n1, VaultNode, :set_knob, [actor, 99])
    assert 77 == call(n1, VaultNode, :read_knob, [])
    assert {:ok, _} = call(n2, VaultNode, :set_knob, [actor, 88])
    assert 88 == call(n1, VaultNode, :read_knob, [])
  end

  test "retirement waits for an open write with the old key, then refuses", ctx do
    %{a: a, b: b, db: db} = ctx
    n1 = up(db, [a, b])
    n2 = up(db, [b, a])
    old = ids(ctx).a

    retire =
      with_repo(db, fn _ ->
        {:ok, task} =
          Repo.transact(fn ->
            [id, ciphertext] = envelope("open", "p", a)
            insert(id, ciphertext)
            task = Task.async(fn -> call(n2, Rotation, :retire, [old]) end)
            wait_for_lock(db)
            {:ok, task}
          end)

        task
      end)

    assert {:error, {:remaining, 1}} = Task.await(retire)
    assert {:ok, 1} = call(n2, Rotation, :reencrypt, [10])
    assert {:ok, :retired} = call(n2, Rotation, :retire, [old])
    assert {:refused, :check_violation} = call(n1, VaultNode, :create, ["late", "p"])
  end
end
