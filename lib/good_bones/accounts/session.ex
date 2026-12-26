defmodule GoodBones.Accounts.Session do
  @moduledoc "One signed-in browser. `impersonated_user` is set while an admin acts as a user."
  use GoodBones.Schema
  alias GoodBones.Accounts.User

  # The digest of the token is the key. The token itself is only in the browser.
  @primary_key {:token_hash, :binary, redact: true}
  schema "user_sessions" do
    belongs_to :user, User
    belongs_to :impersonated_user, User
    field :expires_at, :utc_datetime_usec
  end
end
