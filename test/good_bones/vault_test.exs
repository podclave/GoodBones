defmodule GoodBones.VaultTest do
  use GoodBones.DataCase, async: false
  alias GoodBones.Vault

  @moduletag :tmp_dir

  # These tests start from a database that has no key yet.
  setup do
    Repo.delete_all("vault_checks")
    :ok
  end

  test "a local vault requires the original key even before the first application secret", %{
    tmp_dir: dir
  } do
    file = Path.join(dir, "local.key")
    assert {:ok, config} = Vault.init(bootstrap: {:local, file})
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600
    original = File.read!(file)
    assert byte_size(original) == 32
    bytes = Cloak.Vault.encrypt!(config, "fixture")
    assert {:ok, "fixture"} = Cloak.Vault.decrypt(config, bytes)
    # Never AES-CTR. See "The Cloak advisory" in docs/settings-and-secrets.md.
    for {_, {cipher, _}} <- config[:ciphers], do: assert(cipher == Cloak.Ciphers.AES.GCM)

    # Not even with the right key, and with either its tag or a tag of its own.
    {_, {_, options}} = hd(config[:ciphers])

    for tag <- [options[:tag], "AES.CTR.V1"] do
      {:ok, ctr} = Cloak.Ciphers.AES.CTR.encrypt("fixture", key: original, tag: tag)
      assert {:ok, "fixture"} = Cloak.Ciphers.AES.CTR.decrypt(ctr, key: original, tag: tag)
      refute match?({:ok, text} when is_binary(text), Cloak.Vault.decrypt(config, ctr))
      id = Ecto.UUID.bingenerate()
      assert {:error, :unavailable} = GoodBones.Secrets.open(id, ctr, "fixture")
    end

    for {bad, reason} <- [
          {:crypto.strong_rand_bytes(32), :vault_key_does_not_match_database},
          {"short", :vault_key_file_missing_or_invalid}
        ] do
      File.write!(file, bad)
      assert {:stop, ^reason} = Vault.init(bootstrap: {:local, file})
    end

    File.rm!(file)
    assert {:stop, _} = Vault.init(bootstrap: {:local, file})
    refute File.exists?(file)
    File.write!(file, original)
    assert {:ok, _} = Vault.init(bootstrap: {:file, file})
  end

  test "secrets without a key check stop the start and stay as they are", %{tmp_dir: dir} do
    file = Path.join(dir, "import.key")

    without_vault_trigger(fn ->
      Repo.query!("INSERT INTO secrets (ciphertext, inserted_at) VALUES ('x', now())")
    end)

    assert {:stop, :vault_key_file_missing_or_invalid} = Vault.init(bootstrap: {:local, file})
    refute File.exists?(file)
    File.write!(file, :crypto.strong_rand_bytes(32))
    assert {:stop, :vault_key_does_not_match_database} = Vault.init(bootstrap: {:file, file})
    refute Repo.exists?("vault_checks")
    assert Repo.aggregate("secrets", :count) == 1
  end

  test "a missing external file is never generated and damaged checks stop startup", %{
    tmp_dir: dir
  } do
    file = Path.join(dir, "external.key")
    assert {:stop, _} = Vault.init(bootstrap: {:file, file})
    refute File.exists?(file)
    File.write!(file, :crypto.strong_rand_bytes(32))
    assert {:ok, _} = Vault.init(bootstrap: {:file, file})
    [[check]] = Repo.query!("SELECT ciphertext FROM vault_checks").rows
    # Keep the key identifier but damage the authenticated part.
    Repo.query!("UPDATE vault_checks SET ciphertext = $1", [binary_part(check, 0, 40)])
    assert {:stop, _} = Vault.init(bootstrap: {:file, file})
  end

  test "unexpected calls are harmless and process status omits the vault configuration" do
    pid = Process.whereis(Vault)
    assert {:error, :unsupported} = GenServer.call(Vault, :unexpected)
    assert pid == Process.whereis(Vault)
    status = :sys.get_status(Vault) |> inspect(limit: :infinity, printable_limit: :infinity)
    assert status =~ "redacted"
    refute status =~ "ciphers"
  end
end
