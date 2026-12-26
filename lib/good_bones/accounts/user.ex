defmodule GoodBones.Accounts.User do
  use GoodBones.Schema

  schema "users" do
    field :email, :string, redact: true
    field :admin, :boolean, default: false
    field :enabled, :boolean, default: true
    field :session_hash, :binary, virtual: true, redact: true
    field :impersonated_by, :map, virtual: true, redact: true
    timestamps()
  end
end
