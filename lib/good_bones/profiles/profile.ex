defmodule GoodBones.Profiles.Profile do
  use GoodBones.Schema
  import Ecto.Changeset

  schema "profiles" do
    field :display_name, :string, redact: true
    field :time_zone, :string, default: "UTC"
    belongs_to :user, GoodBones.Accounts.User
    timestamps()
  end

  @doc "The fields that a user can change. `user_id` is not one of them."
  def changeset(profile, attrs) do
    profile
    |> cast(attrs, [:display_name, :time_zone])
    |> update_change(:display_name, &(&1 && String.trim(&1)))
    |> validate_length(:display_name, max: 80)
    |> validate_format(:display_name, ~r/\A\P{Cc}*\z/u, message: "must be one line of text")
    |> validate_required([:time_zone])
  end
end
