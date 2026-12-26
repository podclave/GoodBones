defmodule GoodBones.Repo.Migrations.CreateKnobEvents do
  use Ecto.Migration

  def change do
    # Ordered numeric IDs: the newest event is the current revision.
    create table(:knob_events, primary_key: [name: :id, type: :bigserial]) do
      add :key, :text, null: false
      add :action, :text, null: false
      # No foreign key, so that the record stays when an account is deleted.
      add :actor_id, :uuid, null: false
      # The value, encrypted. The event stays if someone deletes the secret.
      add :secret_id, references(:secrets, on_delete: :nilify_all)
      timestamps(updated_at: false)
    end

    create constraint(:knob_events, :valid_action, check: "action IN ('set', 'clear')")
    create unique_index(:knob_events, [:secret_id])
    create index(:knob_events, [:key, :id])
  end
end
