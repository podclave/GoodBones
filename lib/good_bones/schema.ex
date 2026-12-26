defmodule GoodBones.Schema do
  @moduledoc """
  The start of every application schema. Use it in place of `Ecto.Schema`.

  It matches the migration defaults in `config/config.exs`: random UUID keys and
  UTC timestamps with microseconds. See `docs/conventions.md`.
  """

  defmacro __using__(_) do
    quote do
      use Ecto.Schema

      @primary_key {:id, :binary_id, autogenerate: true}
      @foreign_key_type :binary_id
      @timestamps_opts [type: :utc_datetime_usec]
    end
  end
end
