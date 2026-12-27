defmodule GoodBonesWeb.PageControllerTest do
  use GoodBonesWeb.ConnCase, async: true
  import GoodBones.AccountFixtures
  import Phoenix.LiveViewTest
  alias GoodBones.{Accounts, Repo}

  setup :register_and_log_in_user

  @walkthrough [
    "Development walkthrough",
    "Open two tabs.",
    "BinaryKV cleanup",
    "Secrets and the vault"
  ]

  test "the home page links only to pages that the user can open", %{conn: conn, user: user} do
    start_oban_monitors()
    assert links(conn) == ["/", "/profile"]
    ordinary = html_response(get(conn, ~p"/"), 200)
    for text <- @walkthrough, do: refute(ordinary =~ text)

    admin = signed_in_conn(user(admin: true))
    admin_links = links(admin)

    assert admin_links == [
             "/",
             "/profile",
             "/admin/users",
             "/admin/knobs",
             "/admin/oban",
             "/admin/sweep",
             "/admin/hot-patches"
           ]

    for path <- admin_links, do: assert(html_response(get(admin, path), 200))

    acting = recycle(post(admin, ~p"/admin/users/#{user.id}/impersonate"))
    assert links(acting) == ["/", "/profile"]
    assert get(acting, ~p"/admin/oban").status == 403
    page = html_response(get(acting, ~p"/"), 200)
    assert page =~ "Return to admin"
    for text <- @walkthrough, do: refute(page =~ text)
  end

  test "an admin can cancel a job but cannot reconnect after revocation", %{conn: conn} do
    start_oban_monitors()
    job = Oban.insert!(Oban.Job.new(%{}, worker: "ExampleWorker", schedule_in: 3600))
    path = ~p"/admin/oban/jobs/#{job.id}"
    assert redirected_to(get(build_conn(), path)) == "/login"
    assert get(conn, path).status == 403

    page = get(signed_in_conn(user(admin: true)), path)
    {:ok, view, _} = live(page)
    view |> element("#detail-cancel") |> render_click()
    assert has_element?(view, "#detail-cancel[disabled]")
    assert Repo.get!(Oban.Job, job.id).state == "cancelled"

    Accounts.revoke_session(get_session(page, :user_token))
    assert {:error, {:redirect, %{to: "/"}}} = live(page)
  end

  # Manual mode skips the two monitors that Oban Web needs.
  defp start_oban_monitors do
    conf = Oban.config()
    name = Oban.Registry.via(Oban, Oban.Sonar)
    start_supervised!({Oban.Met, conf: conf})
    start_supervised!({Oban.Sonar, conf: %{conf | testing: :disabled}, name: name})
  end

  @tag sign_in_for: GoodBones.Accounts.sign_in_for()
  test "the walkthrough describes the compiled sign-in policy", %{sign_in_for: policy} do
    admin = signed_in_conn(user(admin: true))
    page = html_response(get(admin, ~p"/?sign_in_for=anyone"), 200)

    case policy do
      :existing_users -> assert page =~ "Only existing users can sign in."
      :anyone -> assert page =~ "New users can sign up on their first sign-in."
    end
  end

  test "production shows the real pages without the demo text, link and attribution" do
    assigns = %{
      flash: %{},
      current_user: user(admin: true),
      profile: %GoodBones.Profiles.Profile{},
      local_time: ~N[2026-01-01 00:00:00]
    }

    demo = @walkthrough ++ ["/admin/sweep", "https://podclave.com", "sign-in-policy"]
    page = render_component(&GoodBonesWeb.PageHTML.home/1, assigns)
    for text <- demo, do: assert(page =~ text)

    page = render_component(&GoodBonesWeb.PageHTML.home/1, Map.put(assigns, :local_routes, false))
    for text <- demo, do: refute(page =~ text)
    refute page =~ "GoodBones is the foundation"

    assert local_links(page) == [
             "/",
             "/profile",
             "/admin/users",
             "/admin/knobs",
             "/admin/oban",
             "/admin/hot-patches"
           ]
  end

  defp links(conn), do: conn |> get(~p"/") |> html_response(200) |> local_links()

  defp local_links(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("a")
    |> LazyHTML.attribute("href")
    |> Enum.filter(&String.starts_with?(&1, "/"))
  end
end
