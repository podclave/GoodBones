defmodule GoodBones.Repo.Migrations.CreateUsersAndSessions do
  use Ecto.Migration

  def change do
    create table(:users) do
      add :email, :text, null: false
      add :admin, :boolean, null: false, default: false
      add :enabled, :boolean, null: false, default: true
      timestamps()
    end

    create unique_index(:users, [:email])
    create constraint(:users, :normalized_email, check: "email = lower(btrim(email))")

    create table(:login_codes) do
      add :user_id, references(:users, on_delete: :delete_all)
      # Set only for self-registration, and cleared after use or after 15 minutes.
      add :email, :text
      add :source_hash, :binary, null: false
      add :address_hash, :binary, null: false
      add :challenge_hash, :binary
      add :code_hash, :binary
      add :failures, :integer, null: false, default: 0
      add :requested_at, :timestamptz, null: false
    end

    create unique_index(:login_codes, [:challenge_hash])
    create index(:login_codes, [:source_hash, :requested_at])
    create index(:login_codes, [:address_hash, :requested_at])
    create index(:login_codes, [:user_id])
    create index(:login_codes, [:requested_at])

    # The digest of the token is the key. The token itself is only in the browser.
    create table(:user_sessions, primary_key: false) do
      add :token_hash, :binary, primary_key: true
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :impersonated_user_id, references(:users, on_delete: :delete_all)
      add :expires_at, :timestamptz, null: false
    end

    create index(:user_sessions, [:user_id])
    create index(:user_sessions, [:impersonated_user_id])
    create index(:user_sessions, [:expires_at])

    create constraint(:user_sessions, :distinct_identity,
             check: "user_id <> impersonated_user_id"
           )

    # No foreign keys, so that the record stays when an account is deleted.
    create table(:account_events, primary_key: [name: :id, type: :bigserial]) do
      # Null for a change from a trusted console.
      add :actor_id, :uuid
      add :target_id, :uuid, null: false
      add :action, :text, null: false
      timestamps(updated_at: false)
    end

    create constraint(:account_events, :valid_action,
             check: """
             action IN ('create_user', 'create_admin', 'disable', 'enable', 'end_sessions',
               'impersonation_start', 'impersonation_return', 'impersonation_revoke')
             """
           )
  end
end
