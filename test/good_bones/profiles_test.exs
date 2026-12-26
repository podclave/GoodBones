defmodule GoodBones.ProfilesTest do
  use GoodBones.DataCase, async: true
  import GoodBones.AccountFixtures
  alias GoodBones.Profiles
  alias GoodBones.Profiles.{NotifyChange, Profile}

  setup do: %{user: user()}

  test "a user starts with defaults, and reading stores nothing", %{user: user} do
    assert %Profile{display_name: nil, time_zone: "UTC"} = Profiles.get_profile(user)
    refute Repo.exists?(Profile)
  end

  test "save, change and clear a profile in one row", %{user: user} do
    attrs = %{"display_name" => "  Zoë 山田 ", "time_zone" => "Europe/Paris"}
    assert {:ok, %{id: id, display_name: "Zoë 山田"}} = Profiles.update_profile(user, attrs)
    assert %{id: ^id, time_zone: "Europe/Paris"} = Profiles.get_profile(user)

    assert {:ok, %{id: ^id, display_name: nil, time_zone: "Europe/Paris"}} =
             Profiles.update_profile(user, %{"display_name" => "   "})

    assert Repo.aggregate(Profile, :count) == 1
  end

  test "each profile has its own deadline and the job reads the last save", %{user: user} do
    :ok = NotifyChange.subscribe(user)
    {:ok, first} = Profiles.update_profile(user, %{display_name: "First"})
    [job] = Repo.all(Oban.Job)
    assert job.args == %{"profile_id" => first.id}
    assert job.state == "scheduled"
    assert DateTime.after?(job.scheduled_at, first.updated_at)
    assert {:ok, ^first} = Profiles.update_profile(user, %{display_name: "First"})
    assert Repo.reload!(job) == job

    # Even a due job can move if no worker has claimed it yet.
    now = DateTime.utc_now()
    Repo.update!(change(job, state: "available", scheduled_at: now))
    {:ok, last} = Profiles.update_profile(user, %{display_name: "Last"})
    moved = Repo.reload!(job)
    assert moved.state == "scheduled"
    assert DateTime.diff(moved.scheduled_at, now, :second) >= 3

    {:ok, _} = Profiles.update_profile(user(), %{})
    assert Repo.aggregate(Oban.Job, :count) == 2
    assert Repo.reload!(job) == moved
    Repo.update_all(Oban.Job, set: [scheduled_at: now])
    assert %{success: 2} = Oban.drain_queue(queue: :maintenance, with_scheduled: true)
    assert_received {:profile_changed, stamp}
    assert stamp == last.updated_at
    refute_received {:profile_changed, _}
  end

  test "an early claim waits and a deleted profile needs no notice", %{user: user} do
    :ok = NotifyChange.subscribe(user)
    {:ok, profile} = Profiles.update_profile(user, %{})
    assert %{snoozed: 1} = Oban.drain_queue(queue: :maintenance, with_scheduled: true)
    Repo.delete!(profile)
    Repo.update_all(Oban.Job, set: [scheduled_at: DateTime.utc_now()])
    assert %{success: 1} = Oban.drain_queue(queue: :maintenance, with_scheduled: true)
    refute_received {:profile_changed, _}
  end

  test "refuse values that are not a name or a time zone", %{user: user} do
    for {field, value, message} <- [
          {:display_name, String.duplicate("a", 81), "should be at most 80 character(s)"},
          {:display_name, "two\nlines", "must be one line of text"},
          {:display_name, "null\0byte", "must be one line of text"},
          {:display_name, %{}, "is invalid"},
          {:time_zone, nil, "can't be blank"},
          {:time_zone, "Mars/Base", "is not a known time zone"},
          # Postgres accepts these two in AT TIME ZONE, but they are not in the list.
          {:time_zone, "EST5EDT", "is not a known time zone"},
          {:time_zone, "+03", "is not a known time zone"},
          {:time_zone, "UTC\0", "is not a known time zone"}
        ] do
      assert {:error, changeset} = Profiles.update_profile(user, %{to_string(field) => value})
      assert errors_on(changeset) == %{field => [message]}
    end

    refute Repo.exists?(Profile)
    refute Repo.exists?(Oban.Job)
  end

  test "two users are separate, and the owner never comes from the input", %{user: user} do
    other = user()
    {:ok, theirs} = Profiles.update_profile(other, %{"display_name" => "Other"})

    forged = %{"id" => theirs.id, "user_id" => other.id, "display_name" => "Mine"}
    assert {:ok, mine} = Profiles.update_profile(user, forged)
    assert mine.user_id == user.id
    assert mine.id != theirs.id
    assert Profiles.get_profile(other) == theirs
  end

  test "an admin who impersonates can read the profile but not change it", %{user: user} do
    {:ok, saved} = Profiles.update_profile(user, %{"display_name" => "Target"})
    [notice] = Repo.all(Oban.Job)
    {_, token} = sign_in(user(admin: true))
    {:ok, token} = GoodBones.Accounts.impersonate(token, user.id)
    acting = GoodBones.Accounts.current_user(token)

    assert Profiles.get_profile(acting) == saved
    assert Profiles.update_profile(acting, %{"display_name" => "X"}) == {:error, :impersonating}
    assert Profiles.get_profile(user) == saved
    assert Repo.reload!(notice) == notice
  end

  test "the local time follows the time zone" do
    utc = Profiles.local_time(%Profile{})
    # India has one offset all year.
    india = Profiles.local_time(%Profile{time_zone: "Asia/Kolkata"})
    assert NaiveDateTime.diff(india, utc, :minute) == 330
  end
end
