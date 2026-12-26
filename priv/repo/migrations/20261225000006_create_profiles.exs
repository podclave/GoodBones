defmodule GoodBones.Repo.Migrations.CreateProfiles do
  use Ecto.Migration

  def change do
    create table(:profiles) do
      # A profile has no value without its user.
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :display_name, :text
      add :time_zone, :text, default: "UTC", null: false
      timestamps()
    end

    create unique_index(:profiles, [:user_id])
  end
end
