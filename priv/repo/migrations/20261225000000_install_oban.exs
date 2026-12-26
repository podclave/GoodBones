defmodule GoodBones.Repo.Migrations.InstallOban do
  use Ecto.Migration

  # Oban owns its tables and types. Add a new migration for each later version.
  def up, do: Oban.Migrations.up(version: 14)
  def down, do: Oban.Migrations.down(version: 1)
end
