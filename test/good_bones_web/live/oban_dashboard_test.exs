defmodule GoodBonesWeb.ObanDashboardTest do
  use GoodBonesWeb.ConnCase, async: false

  import GoodBones.AccountFixtures
  import Phoenix.LiveViewTest
  alias GoodBones.{Accounts, Repo}

  setup do
    start_oban_dashboard()
    admin = user(admin: true)
    # Schedule refreshes ourselves so they cannot race the event under test.
    conn = put_connect_params(signed_in_conn(admin), %{"init_state" => %{"oban:refresh" => -1}})
    %{conn: conn, admin: admin}
  end

  test "an admin can inspect jobs and navigate to queues", %{conn: conn} do
    page = get(conn, ~p"/admin/oban")
    assert get_resp_header(page, "cache-control") == ["no-store"]
    {:ok, view, _} = live(page)
    assert has_element?(view, "#jobs-page")
    render_patch(view, ~p"/admin/oban/queues")
    assert has_element?(view, "#queues-page")
  end

  test "signed-out, ordinary and impersonating users cannot enter over HTTP or LiveView", %{
    conn: conn
  } do
    page = get(conn, ~p"/admin/oban")
    ordinary = get(signed_in_conn(user()), ~p"/")
    acting = post(signed_in_conn(user(admin: true)), ~p"/admin/users/#{user().id}/impersonate")
    assert redirected_to(acting) == "/"

    for path <- ~w(
      /admin/oban /admin/oban/queues /admin/oban/jobs/1
      /admin/oban/js-test /admin/oban/css-test /admin/oban/fonts/inter-test
    ) do
      assert redirected_to(get(build_conn(), path)) == "/login"
      assert get(recycle(ordinary), path).status == 403
      assert get(recycle(acting), path).status == 403
    end

    # Reuse the signed HTML but supply the session from the socket connection.
    for session <- [%{}, get_session(ordinary), get_session(acting)] do
      assert {:error, {:redirect, %{to: "/"}}} = live(put_in(page.private.plug_session, session))
    end
  end

  test "even direct component events cannot change a job", %{conn: conn} do
    job =
      Oban.insert!(Oban.Job.new(%{}, worker: "ExampleWorker", queue: :example, schedule_in: 3600))

    page = get(conn, ~p"/admin/oban/jobs/#{job.id}")
    {:ok, view, _} = live(page)
    assert has_element?(view, "#job-details", "ExampleWorker")
    assert has_element?(view, "#detail-cancel[disabled]")

    # Send events to the component without using its disabled buttons.
    detail = with_target(view, "#job-details")
    render_submit(detail, "save-job", %{"priority" => "3"})
    for event <- ~w(cancel retry delete), do: render_click(detail, event)
    render_async(view)
    assert %{priority: 0, state: "scheduled"} = Repo.get!(Oban.Job, job.id)

    Accounts.revoke_session(get_session(page, :user_token))
    render_click(detail, "cancel")
    send(view.pid, :refresh)
    assert_redirect(view, "/")
    assert Repo.get!(Oban.Job, job.id).state == "scheduled"
  end

  for change <- [:revoked, :disabled, :demoted, :impersonating] do
    test "a #{change} session loses HTTP, open page and reconnect access", %{
      conn: conn,
      admin: admin
    } do
      page = get(conn, ~p"/admin/oban")
      {:ok, view, _} = live(page)

      case unquote(change) do
        :revoked ->
          Accounts.revoke_session(get_session(page, :user_token))

        :disabled ->
          Repo.update!(Ecto.Changeset.change(admin, enabled: false))

        :demoted ->
          Repo.update!(Ecto.Changeset.change(admin, admin: false))

        :impersonating ->
          assert redirected_to(post(conn, ~p"/admin/users/#{user().id}/impersonate")) == "/"
      end

      assert {:error, {:redirect, %{to: "/"}}} =
               render_click(view, "toggle-section", %{"name" => "queues"})

      assert {:error, {:redirect, %{to: "/"}}} = live(page)

      response = get(conn, ~p"/admin/oban")

      if unquote(change) == :demoted do
        assert response.status == 403
      else
        assert redirected_to(response) == "/login"
      end
    end
  end
end
