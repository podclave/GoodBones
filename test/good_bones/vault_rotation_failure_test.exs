defmodule GoodBones.VaultRotationFailureTest do
  use GoodBones.VaultCase, async: true

  test "wrong, missing or unannounced keys stop the start and change nothing", ctx do
    %{a: a, b: b, c: c, db: db, tmp_dir: dir} = ctx
    old = seed(db, a, 2)
    before = dump(db)
    short = Path.join(dir, "short.key")
    File.write!(short, "short")
    absent = Path.join(dir, "absent.key")

    refused(db, [[c]])
    # A flip before any node has announced the key is refused.
    refused(db, [[b, a], [a, short], [a, absent], [a, a]])
    refute File.exists?(absent)
    assert before == dump(db)

    n1 = up(db, [a, b])
    staged = dump(db)
    # Every node must agree on the next key.
    refused(db, [[a, c], [c, b]])
    assert staged == dump(db)
    all_readable([n1], old)

    # A wrong staged key can be retired before use. The next one is then accepted.
    assert {:ok, :retired} = call(n1, Rotation, :retire, [ids(ctx).b])
    refused(db, [[b, a]])
    all_readable([up(db, [a, c])], old)
    assert %{a: "active", b: "retired", c: "staged"} = states(ctx)
  end

  test "a node lost during a batch leaves whole rows, and another node finishes", ctx do
    %{a: a, b: b, db: db} = ctx
    old = seed(db, a, 6)
    up(db, [a, b])
    n1 = up(db, [b, a])
    assert {:ok, 2} = call(n1, Rotation, :reencrypt, [2])
    before = dump(db)

    with_repo(db, fn _ ->
      # Hold the write key's row so that the batch stops inside its transaction.
      Repo.transact(fn ->
        Repo.query!("SELECT 1 FROM vault_checks WHERE key_id = $1 FOR UPDATE", [ids(ctx).b])
        :peer.cast(n1, Rotation, :reencrypt, [100])
        wait_for_lock(db)
        kill(n1)
        {:ok, nil}
      end)
    end)

    wait_until(fn -> lock_waiters(db) == 0 end)
    assert before == dump(db)

    n2 = up(db, [b, a])
    all_readable([n2], old)
    assert {:ok, 4} = call(n2, Rotation, :reencrypt, [100])
    assert {:ok, :retired} = call(n2, Rotation, :retire, [ids(ctx).a])
    all_readable([up(db, [b])], old)
  end

  test "a damaged row blocks the batch and the proof without being changed", ctx do
    %{a: a, b: b, db: db} = ctx
    [{id, _} | _] = Enum.to_list(seed(db, a, 3))
    up(db, [a, b])
    n = up(db, [b, a])

    damage = fn ->
      with_repo(db, fn _ ->
        # A storage fault does not pass through the trigger.
        Repo.transact(fn ->
          Repo.query!("SET LOCAL session_replication_role = replica")

          Repo.query!(
            "UPDATE secrets SET ciphertext = set_byte(ciphertext, length(ciphertext) - 1, get_byte(ciphertext, length(ciphertext) - 1) # 1) WHERE id = $1",
            [Ecto.UUID.dump!(id)]
          )

          {:ok, nil}
        end)
      end)
    end

    damage.()
    before = dump(db)
    assert {:error, {:unreadable, ^id}} = call(n, Rotation, :reencrypt, [100])
    assert before == dump(db)
    damage.()
    assert {:ok, 3} = call(n, Rotation, :reencrypt, [100])

    # The right tag is not enough. Retirement authenticates every value.
    damage.()
    assert {:error, {:unreadable, ^id}} = call(n, Rotation, :retire, [ids(ctx).a])
    assert %{a: "active"} = states(ctx)
  end

  test "only a registered, active key can write, and refused writes change nothing", ctx do
    %{a: a, b: b, c: c, db: db} = ctx
    old = seed(db, a, 3)
    n1 = up(db, [a, b])
    all_readable([n1], old)

    # Every supported writer works: secrets, Knob and re-encryption.
    id = call(n1, Secrets, :create!, ["new", "p"])
    actor = call(n1, VaultNode, :actor, [])
    assert {:ok, _} = call(n1, VaultNode, :set_knob, [actor, 30])
    n2 = up(db, [b, a])
    assert {:ok, 5} = call(n2, Rotation, :reencrypt, [100])
    all_readable([n1, n2], Map.put(old, id, {"p", "new"}))
    before = secrets(db)

    with_repo(db, fn _ ->
      # An unregistered key, and bytes without a key identifier.
      [_, unregistered] = envelope("lost", "p", c)

      for ciphertext <- [unregistered, "unknown"] do
        new = Ecto.UUID.bingenerate()

        assert_raise Postgrex.Error, ~r/not registered and cannot write/, fn ->
          insert(new, ciphertext)
        end

        assert_raise Postgrex.Error, ~r/not registered and cannot write/, fn ->
          Repo.query!("UPDATE secrets SET ciphertext = $2 WHERE id = $1", [
            Ecto.UUID.dump!(id),
            ciphertext
          ])
        end
      end
    end)

    assert before == secrets(db)
  end
end
