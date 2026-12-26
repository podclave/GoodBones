defmodule GoodBonesWeb.UserLiveTest do
  use GoodBones.DataCase, async: false
  import GoodBones.AccountFixtures
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  alias GoodBones.Accounts

  @endpoint GoodBonesWeb.Endpoint

  setup do
    admin = user(admin: true)
    conn = signed_in_conn(admin)
    {:ok, view, _} = live(conn, "/admin/users")
    %{admin: admin, conn: conn, view: view}
  end

  test "create a user, see form errors, and find the user again", %{view: view, admin: admin} do
    view |> element("#new") |> render_click()
    form = form(view, "#user-form", user: %{email: "not an address"})
    assert render_change(form) =~ "has invalid format"
    view |> form("#user-form", user: %{email: admin.email}) |> render_submit()
    assert has_element?(view, "#user-form", "has already been taken")
    view |> form("#user-form", user: %{email: "new@example.invalid"}) |> render_submit()
    refute has_element?(view, "#user-form")
    assert has_element?(view, "#events", "#{admin.email} created user new@example.invalid")

    html = view |> form("#search", search: "new@") |> render_change()
    assert html =~ "new@example.invalid"
    refute has_element?(view, "#user-#{admin.id}")
    assert_patch(view, "/admin/users")
  end

  test "disable closes the user's open pages at once", %{view: view} do
    user = user()
    home = get(signed_in_conn(user), "/")
    @endpoint.subscribe(Plug.Conn.get_session(home, :live_socket_id))
    view |> form("#search", search: user.email) |> render_change()
    row = "#user-#{user.id}"
    assert has_element?(view, row, "1 live session")

    view |> element("#{row} button", "Disable") |> render_click()
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    assert has_element?(view, row, "Disabled")
    refute has_element?(view, "#{row} button", "Impersonate")
    view |> element("#{row} button", "Enable") |> render_click()
    refute has_element?(view, row, "Disabled")
    assert redirected_to(post(recycle(home), "/logout")) == "/login"
  end

  test "end a session and an impersonation from the list", %{view: view} do
    user = user()
    sign_in(user)
    {helper, token} = sign_in(user(admin: true))
    {:ok, acting} = Accounts.impersonate(token, user.id)
    view |> form("#search", search: user.email) |> render_change()
    row = "#user-#{user.id}"
    assert has_element?(view, row, "Impersonated now by #{helper.email}")
    view |> element("#{row} button", "End sessions") |> render_click()
    refute has_element?(view, row, "Impersonated now")
    refute has_element?(view, "#{row} button", "End sessions")
    refute Accounts.current_user(acting)
  end

  test "an admin has no button to disable their own account", %{view: view, admin: admin} do
    row = "#user-#{admin.id}"
    assert has_element?(view, row, "You")
    refute has_element?(view, "#{row} button")
    assert render_click(view, "disable", %{"id" => admin.id}) =~ "cannot disable your own"
    assert Repo.reload!(admin).enabled
  end

  test "damaged events and page numbers do no harm", %{view: view, conn: conn} do
    for {event, params} <- [
          {"disable", %{"id" => "x"}},
          {"disable", %{}},
          {"create", %{"user" => "x"}},
          {"search", %{"search" => %{}}},
          {"unknown", %{}}
        ],
        do: assert(render_click(view, event, params) =~ "Users")

    for page <- ["0", "-1", "x", "99999999999"] do
      {:ok, _, html} = live(conn, "/admin/users?page=#{page}")
      assert html =~ "live session"
    end
  end
end
