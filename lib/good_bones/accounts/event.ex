defmodule GoodBones.Accounts.Event do
  @moduledoc "One recorded account change. A nil actor means a trusted console."
  use GoodBones.Schema

  # Plain IDs, not associations, so that an event can outlive its accounts.
  @primary_key {:id, :id, autogenerate: true}
  schema "account_events" do
    field :actor_id, :binary_id
    field :target_id, :binary_id
    field :action, :string
    timestamps(updated_at: false)
  end
end
