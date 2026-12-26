defmodule GoodBones.Repo.Migrations.CreateBinaryKv do
  use Ecto.Migration

  def change do
    create table(:binary_kv, primary_key: false) do
      add :key, :text, primary_key: true
      add :value, :binary, null: false
      add :expires_at, :timestamptz
    end

    create constraint(:binary_kv, :valid_key_length,
             check: "octet_length(key) BETWEEN 1 AND 1024"
           )

    create index(:binary_kv, [:expires_at], where: "expires_at IS NOT NULL")
  end
end
