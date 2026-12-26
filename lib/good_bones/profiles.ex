defmodule GoodBones.Profiles do
  @moduledoc """
  The display name and time zone of each user. This is the example to copy for an
  ordinary feature.

  Each function takes the user from `current_user`, never an ID from the browser, so a
  user can reach only their own profile. During impersonation, `current_user` is the
  target: the admin sees the target's profile, but cannot change it.
  """
  import Ecto.Query
  alias GoodBones.Accounts.User
  alias GoodBones.Profiles.{NotifyChange, Profile}
  alias GoodBones.Repo

  @doc "The user's profile. Before the first save, it is a new one with the defaults."
  def get_profile(%User{id: id}),
    do: Repo.get_by(Profile, user_id: id) || %Profile{user_id: id}

  @doc "A changeset for a form."
  def change_profile(%Profile{} = profile, attrs \\ %{}), do: Profile.changeset(profile, attrs)

  @doc "Save the user's own profile. The last save wins."
  def update_profile(%User{impersonated_by: nil} = user, attrs) do
    changeset = user |> get_profile() |> Profile.changeset(attrs) |> validate_time_zone()

    Repo.transact(fn ->
      with {:ok, profile} <- save(changeset) do
        # Only an actual insert or update holds the profile row lock.
        if is_nil(changeset.data.id) or changeset.changes != %{} do
          NotifyChange.schedule!(profile.id)
        end

        {:ok, profile}
      end
    end)
  end

  def update_profile(%User{}, _), do: {:error, :impersonating}

  defp save(changeset) do
    Repo.insert_or_update(changeset,
      # Two first saves can run at the same time, but a user has only one row.
      on_conflict: {:replace, [:display_name, :time_zone, :updated_at]},
      conflict_target: :user_id,
      returning: true
    )
  end

  defp validate_time_zone(changeset) do
    Ecto.Changeset.validate_change(changeset, :time_zone, fn :time_zone, zone ->
      if zone in time_zones(), do: [], else: [time_zone: "is not a known time zone"]
    end)
  end

  @doc "UTC and the region names, such as `Europe/Paris`, that this Postgres server knows."
  def time_zones do
    regions =
      "^(Africa|America|Antarctica|Arctic|Asia|Atlantic|Australia|Europe|Indian|Pacific)/"

    Repo.all(
      from z in "pg_timezone_names",
        where: z.name == "UTC" or fragment("? ~ ?", z.name, ^regions),
        order_by: [desc: z.name == "UTC", asc: z.name],
        select: z.name
    )
  end

  @doc "The date and time now in the time zone of the profile."
  def local_time(%Profile{time_zone: zone}) do
    [[time]] = Repo.query!("SELECT now() AT TIME ZONE $1", [zone]).rows
    time
  end
end
