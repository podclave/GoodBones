defmodule GoodBonesWeb.ProfileLiveTest do
  use GoodBonesWeb.ConnCase, async: true
  import GoodBones.AccountFixtures
  import Phoenix.LiveViewTest
  alias GoodBones.Profiles

  setup :register_and_log_in_user

  test "another tab's save warns the editor and preserves the draft", %{conn: conn} do
    {:ok, editor, _} = live(conn, ~p"/profile")
    {:ok, writer, _} = live(conn, ~p"/profile")
    render_change(form(editor, "#profile-form", profile: %{display_name: "Draft"}))
    render_submit(form(writer, "#profile-form", profile: %{display_name: "Saved"}))
    refute has_element?(editor, "#profile-changed")

    [job] = GoodBones.Repo.all_by(Oban.Job, queue: "maintenance")
    GoodBones.Repo.update!(Ecto.Changeset.change(job, scheduled_at: DateTime.utc_now()))
    assert %{success: 1} = Oban.drain_queue(queue: :maintenance, with_scheduled: true)

    assert has_element?(editor, "#profile-changed")
    assert has_element?(editor, "#profile_display_name[value=Draft]")
    refute has_element?(writer, "#profile-changed")
    render_submit(form(editor, "#profile-form", profile: %{display_name: "Draft"}))
    refute has_element?(editor, "#profile-changed")
  end

  test "edit a profile and see it on the home page", %{conn: conn, user: user} do
    {:ok, view, _} = live(conn, ~p"/profile")
    long = String.duplicate("a", 81)
    form = form(view, "#profile-form", profile: %{display_name: long})
    assert render_change(form) =~ "should be at most 80 character(s)"
    assert render_submit(form) =~ "should be at most 80 character(s)"
    refute has_element?(view, "#flash-info")

    view
    |> form("#profile-form", profile: %{display_name: "Ana <b>", time_zone: "Asia/Tokyo"})
    |> render_submit()

    assert has_element?(view, "#flash-info", "Profile saved.")
    assert %{display_name: "Ana <b>", time_zone: "Asia/Tokyo"} = Profiles.get_profile(user)
    home = html_response(get(conn, ~p"/"), 200)
    assert home =~ "Hello, Ana &lt;b&gt;"
    assert home =~ "(Asia/Tokyo)"
  end

  test "each user sees and changes only their own profile", %{conn: conn, user: user} do
    other = user()
    {:ok, theirs} = Profiles.update_profile(other, %{"display_name" => "Other person"})
    {:ok, view, html} = live(conn, ~p"/profile?user_id=#{other.id}")
    refute html =~ "Other person"

    forged = %{"user_id" => other.id, "id" => theirs.id, "display_name" => "Mine"}
    render_submit(view, "save", %{"profile" => forged, "user_id" => other.id})
    assert Profiles.get_profile(user).display_name == "Mine"
    assert Profiles.get_profile(other) == theirs
  end

  test "an impersonating admin sees the target's profile and cannot save", %{user: user} do
    admin = user(admin: true)
    {:ok, theirs} = Profiles.update_profile(user, %{"display_name" => "Target"})
    {:ok, _} = Profiles.update_profile(admin, %{"display_name" => "Admin name"})
    conn = recycle(post(signed_in_conn(admin), ~p"/admin/users/#{user.id}/impersonate"))

    {:ok, view, html} = live(conn, ~p"/profile")
    assert html =~ "Target"
    refute html =~ "Admin name"
    assert has_element?(view, "#read-only")
    refute has_element?(view, "#profile-form")

    # A hand-made event does not pass either.
    html = render_submit(view, "save", %{"profile" => %{"display_name" => "Changed"}})
    assert html =~ "Only the user can change this profile."
    assert Profiles.get_profile(user) == theirs
    assert Profiles.get_profile(admin).display_name == "Admin name"
  end

  test "a signed-out browser and an ended session cannot use the page", %{conn: conn} do
    assert redirected_to(get(build_conn(), ~p"/profile")) == "/login"
    {:ok, view, _} = live(conn, ~p"/profile")
    GoodBones.Accounts.revoke_session(get_session(get(conn, ~p"/"), :user_token))

    assert {:error, {:redirect, %{to: "/"}}} =
             render_submit(view, "save", %{"profile" => %{"display_name" => "Late"}})

    refute GoodBones.Repo.exists?(Profiles.Profile)
  end
end
