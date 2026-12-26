defmodule GoodBones.Release do
  @moduledoc "Database tasks for a release, which does not contain Mix."

  @doc "Apply pending migrations. Run it once for each deploy, before the new nodes start."
  def migrate do
    {:ok, _} = Application.ensure_all_started(:ssl)
    :ok = Application.ensure_loaded(:good_bones)

    for repo <- Application.fetch_env!(:good_bones, :ecto_repos) do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end

    :ok
  end
end
