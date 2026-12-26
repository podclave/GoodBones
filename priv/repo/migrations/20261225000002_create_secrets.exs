defmodule GoodBones.Repo.Migrations.CreateSecrets do
  use Ecto.Migration

  def up do
    # Cloak stores the key's tag in front of each value: type, length, "GCM.v1.",
    # key id. Null means damaged bytes. Never replace the body: Postgres would not
    # recompute the stored column.
    execute """
    CREATE FUNCTION good_bones_vault_key_id(ciphertext bytea) RETURNS text
    LANGUAGE sql IMMUTABLE
    RETURN CASE WHEN substring(ciphertext from 1 for 9) = '\\x011f47434d2e76312e'::bytea
      THEN encode(substring(ciphertext from 10 for 24), 'escape') END
    """

    # One row for each vault key. The ciphertext proves that a node has that key.
    execute """
    CREATE TABLE vault_checks (
      key_id text GENERATED ALWAYS AS (good_bones_vault_key_id(ciphertext)) STORED PRIMARY KEY,
      ciphertext bytea NOT NULL,
      state text NOT NULL CONSTRAINT known_state CHECK (state IN ('staged', 'active', 'retired'))
    )
    """

    create table(:secrets) do
      add :ciphertext, :binary, null: false
      timestamps(updated_at: false)
    end

    # Only an active key can write. A missing key, or a value without a key id, is
    # also refused. The share lock makes retirement wait for open writes.
    execute """
    CREATE FUNCTION good_bones_check_vault_key() RETURNS trigger LANGUAGE plpgsql AS $$
    DECLARE key_state text;
    BEGIN
      SELECT state INTO key_state FROM vault_checks
      WHERE key_id = good_bones_vault_key_id(NEW.ciphertext) FOR SHARE;
      IF key_state IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'vault key is % and cannot write', coalesce(key_state, 'not registered')
          USING ERRCODE = 'check_violation';
      END IF;
      RETURN NEW;
    END $$
    """

    execute """
    CREATE TRIGGER check_vault_key BEFORE INSERT OR UPDATE OF ciphertext ON secrets
    FOR EACH ROW EXECUTE FUNCTION good_bones_check_vault_key()
    """
  end

  def down do
    drop table(:secrets)
    drop table(:vault_checks)
    execute "DROP FUNCTION good_bones_check_vault_key()"
    execute "DROP FUNCTION good_bones_vault_key_id(bytea)"
  end
end
