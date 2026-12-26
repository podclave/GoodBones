defmodule GoodBones.SecretsTest do
  use GoodBones.DataCase, async: true
  alias GoodBones.Secrets

  test "values round trip by id, use fresh ciphertext and reject substitution or damage" do
    bytes = :crypto.strong_rand_bytes(48)
    a = Secrets.create!(bytes)
    b = Secrets.create!(bytes)
    assert {:ok, ^bytes} = Secrets.fetch(a)
    assert {:ok, ^bytes} = Secrets.fetch(b)
    assert {:error, :unavailable} = Secrets.fetch(a, "patch:tester")
    assert {:error, :unavailable} = Secrets.fetch(Ecto.UUID.generate())

    payload = ciphertext(a)
    refute payload == ciphertext(b)
    refute String.contains?(payload, bytes)

    last = byte_size(payload) - 1
    <<start::binary-size(^last), tail>> = payload

    for damaged <- [ciphertext(b), <<start::binary, Bitwise.bxor(tail, 1)>>, <<>>] do
      without_vault_trigger(fn ->
        Repo.query!(
          "UPDATE secrets SET ciphertext = $1 WHERE id = $2",
          [damaged, Ecto.UUID.dump!(a)],
          log: false
        )
      end)

      assert {:error, :unavailable} = Secrets.fetch(a)
    end
  end

  test "an invalid purpose cannot disclose the secret in a formatted exception" do
    marker = Ecto.UUID.generate()

    try do
      Secrets.create!(marker, nil)
      flunk("an invalid purpose was accepted")
    rescue
      error in ArgumentError ->
        refute Exception.format(:error, error, __STACKTRACE__) =~ marker
    end
  end

  defp ciphertext(id) do
    [[stored]] =
      Repo.query!(
        "SELECT ciphertext FROM secrets WHERE id=$1",
        [Ecto.UUID.dump!(id)],
        log: false
      ).rows

    stored
  end
end
