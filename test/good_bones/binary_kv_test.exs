defmodule GoodBones.BinaryKVTest do
  use GoodBones.DataCase, async: true

  alias GoodBones.BinaryKV

  test "binary values round trip exactly, including empty bytes" do
    key = "example:π"
    assert BinaryKV.get(key) == nil
    assert :ok = BinaryKV.put(key, <<0, 255, 1>>)
    assert BinaryKV.get(key) == <<0, 255, 1>>
    refute BinaryKV.put_new(key, "ignored", ttl: 10)
    assert :ok = BinaryKV.put(key, "")
    assert BinaryKV.get(key) == ""
    assert :ok = BinaryKV.delete(key)
    assert :ok = BinaryKV.delete(key)
    assert BinaryKV.get(key) == nil
  end

  test "replacement resets expiry and a failed claim preserves both value and deadline" do
    assert BinaryKV.put_new("a", "first", ttl: 600)
    deadline = deadline("a")
    assert %DateTime{} = deadline
    refute BinaryKV.put_new("a", "second")
    assert BinaryKV.get("a") == "first"
    assert deadline("a") == deadline

    BinaryKV.put("a", "replacement")
    assert deadline("a") == nil
    assert BinaryKV.get("a") == "replacement"
  end

  test "an expired row is already absent and can be claimed before cleanup" do
    Repo.query!("""
    INSERT INTO binary_kv (key, value, expires_at) VALUES ('old', 'x', statement_timestamp())
    """)

    assert BinaryKV.get("old") == nil
    assert BinaryKV.put_new("old", "new", ttl: 60)
    assert BinaryKV.get("old") == "new"
    assert BinaryKV.delete_expired(1) == 0
  end

  test "invalid keys and options cannot overwrite an entry" do
    key = String.duplicate("π", 512)
    BinaryKV.put(key, "keep")

    for invalid <- [nil, "", <<255>>, "a\0b", key <> "x"] do
      assert_raise ArgumentError, fn -> BinaryKV.get(invalid) end
    end

    for opts <- [
          [ttl: 0],
          [ttl: -1],
          [ttl: 1.5],
          [ttl: 2_147_483_648],
          [ttl: 1, ttl: 2],
          [typo: 2]
        ] do
      assert_raise ArgumentError, fn -> BinaryKV.put(key, "bad", opts) end
    end

    assert BinaryKV.get(key) == "keep"
  end

  test "nested values, encoded-looking bytes and nil keep their identities" do
    value = %{items: [{"one", [1, false, :ok]}], bytes: :erlang.term_to_binary(42)}
    BinaryKV.put("term", value)
    assert BinaryKV.fetch("term") == {:ok, value}
    BinaryKV.put("term", nil)
    assert BinaryKV.fetch("term") == {:ok, nil}
    refute BinaryKV.put_new("term", :taken)
    assert :error = BinaryKV.fetch("missing")
  end

  test "rejects nested functions before writes and unsafe or damaged encoded rows on read" do
    BinaryKV.put("a", :original)
    assert_raise ArgumentError, fn -> BinaryKV.put("a", %{items: [&String.trim/1]}) end
    assert BinaryKV.get("a") == :original

    new_name = Ecto.UUID.generate()
    unknown_atom = <<131, 119, byte_size(new_name), new_name::binary>>

    for bytes <- [
          <<0>>,
          :erlang.term_to_binary([&String.trim/1]),
          :erlang.term_to_binary(String.duplicate("x", 1_000), [:compressed]),
          :erlang.term_to_binary(42) <> "extra",
          unknown_atom
        ] do
      Repo.query!("UPDATE binary_kv SET value = $1 WHERE key = 'a'", [bytes], log: false)
      assert_raise ArgumentError, fn -> BinaryKV.get("a") end
    end

    assert_raise ArgumentError, fn -> String.to_existing_atom(new_name) end
  end

  test "the byte limit includes encoding overhead and applies before decoding stored bytes" do
    # The external format adds a version, a type tag and a four-byte length.
    limit = 1_048_576
    fits = :binary.copy("x", limit - 6)
    assert :ok = BinaryKV.put("size", fits)
    assert_raise ArgumentError, ~r/exceeds/, fn -> BinaryKV.put("size", fits <> "x") end
    assert BinaryKV.get("size") == fits
    bytes = :binary.copy("x", limit + 1)
    Repo.query!("UPDATE binary_kv SET value = $1 WHERE key = 'size'", [bytes], log: false)
    assert_raise ArgumentError, ~r/exceeds/, fn -> BinaryKV.fetch("size") end
    assert :ok = BinaryKV.delete("size")
  end

  defp deadline(key) do
    [[deadline]] = Repo.query!("SELECT expires_at FROM binary_kv WHERE key = $1", [key]).rows
    deadline
  end
end
