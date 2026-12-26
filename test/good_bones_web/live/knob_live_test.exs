defmodule GoodBonesWeb.KnobLiveTest do
  use GoodBones.DataCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Plug.Conn
  import GoodBones.AccountFixtures
  import ExUnit.CaptureLog
  alias GoodBones.{Accounts, Knob}
  alias GoodBonesWeb.KnobForm

  @endpoint GoodBonesWeb.Endpoint
  @path "/admin/knobs"

  setup do
    start_supervised!(Knob.Cache)
    admin = user(admin: true)
    %{conn: signed_in_conn(admin), admin: admin}
  end

  test "only a signed-in admin can open the editor", %{conn: conn} do
    assert redirected_to(get(build_conn(), @path)) == "/login"
    assert get(signed_in_conn(user()), @path).status == 403
    conn = get(conn, @path)
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    html = html_response(conn, 200)
    assert html =~ "Runtime settings"
    refute html =~ "DATABASE_URL"
    refute html =~ "secret_key_base"
    refute html =~ "vault"
    {:ok, view, _} = live(conn)
    render_click(view, "edit", %{"key" => "secret_key_base"})
    refute has_element?(view, "#editor")
  end

  test "the server checks numeric limits and supplies the actor, then restores defaults", %{
    conn: conn,
    admin: admin
  } do
    view = open(conn)
    view |> element("#edit-sweep_seconds") |> render_click()
    assert has_element?(view, "input[value='60']")
    submit(view, %{"number" => "0"})
    assert has_element?(view, "[role=alert]")
    assert Knob.get(:sweep_seconds) == 60
    submit(view, %{"number" => "31", "actor" => "forged"})
    assert Knob.get(:sweep_seconds) == 31
    assert has_element?(view, "#history", "#{admin.email} set")
    refute has_element?(view, "#editor")
    view |> element("#edit-sweep_seconds") |> render_click()
    view |> element("#clear") |> render_click()
    assert Knob.get(:sweep_seconds) == 60
    assert has_element?(view, "#history", "#{admin.email} cleared")
  end

  test "a boolean draft accepts only true or false" do
    draft = KnobForm.new(:boolean, 0, false)
    assert %{valid?: false} = KnobForm.changeset(draft, :boolean, %{"switch" => "yes"})
    assert %{valid?: false} = KnobForm.changeset(draft, :boolean, %{"switch" => ""})
    changeset = KnobForm.changeset(draft, :boolean, %{"switch" => "true"})
    assert KnobForm.value(:boolean, Ecto.Changeset.apply_changes(changeset))
  end

  test "editable pairs preserve blanks and reject duplicates without losing the draft", %{
    conn: conn
  } do
    view = open(conn)
    view |> element("#edit-job_labels") |> render_click()
    add_pair(view)
    first = %{"key" => "region", "value" => "synthetic marker"}
    view |> form("#editor", knob: %{pairs: %{"0" => first}}) |> render_change()
    add_pair(view)
    assert has_element?(view, ~s(input[value="synthetic marker"]))
    view |> form("#editor", knob: %{pairs: %{"0" => first, "1" => first}}) |> render_submit()
    assert has_element?(view, "[role=alert]", "only once")
    assert Knob.get(:job_labels) == %{}
    other = %{"key" => "owner", "value" => ""}
    view |> form("#editor", knob: %{pairs: %{"0" => first, "1" => other}}) |> render_submit()
    assert Knob.get(:job_labels) == %{"region" => "synthetic marker", "owner" => ""}
    refute render(view) =~ "synthetic marker"
    view |> element("#edit-job_labels") |> render_click()
    remove_pair(view, "0")
    view |> form("#editor") |> render_submit()
    assert Knob.get(:job_labels) == %{"region" => "synthetic marker"}
  end

  test "pairs keep their order and blanks while rows are added, removed and refused", %{
    conn: conn,
    admin: admin
  } do
    {:ok, _} = Knob.set(:job_labels, %{"b" => "2", "a" => "1"}, actor: actor(conn))
    view = open(conn)
    view |> element("#edit-job_labels") |> render_click()
    assert rows(view) == [{"a", "1"}, {"b", "2"}]

    add_pair(view)
    refute has_element?(view, "#editor [role=alert]")
    typed = %{"0" => pair("z", "  "), "1" => pair("b", "two"), "2" => pair(" ", "kept")}
    view |> form("#editor", knob: %{pairs: typed}) |> render_change()
    expected = [{"z", "  "}, {"b", "two"}, {" ", "kept"}]
    assert rows(view) == expected

    # A refused submit names the problem and keeps every row.
    view |> form("#editor") |> render_submit()
    assert has_element?(view, "#editor [role=alert]", "nonblank key")
    assert rows(view) == expected

    # Another setting changes and this list refreshes behind the form.
    {:ok, _} = Knob.set(:sweep_seconds, 44, actor: actor(conn))
    assert has_element?(view, "#history", "#{admin.email} set sweep_seconds")
    assert rows(view) == expected

    remove_pair(view, "1")
    assert rows(view) == [{"z", "  "}, {" ", "kept"}]
    view |> form("#editor", knob: %{pairs: %{"1" => pair("y", "")}}) |> render_submit()
    assert Knob.get(:job_labels) == %{"z" => "  ", "y" => ""}

    # Removing every pair is an edit too.
    view |> element("#edit-job_labels") |> render_click()
    remove_pair(view, "0")
    remove_pair(view, "0")
    assert rows(view) == []
    view |> form("#editor") |> render_submit()
    assert Knob.get(:job_labels) == %{}
    assert {_, :set} = Knob.Cache.status(:job_labels)
  end

  test "a stale save of pairs keeps all rows until the editor cancels", %{conn: conn} do
    view = open(conn)
    view |> element("#edit-job_labels") |> render_click()
    add_pair(view)
    add_pair(view)
    typed = %{"0" => pair("mine", "1"), "1" => pair("also mine", "")}
    view |> form("#editor", knob: %{pairs: typed}) |> render_change()
    {:ok, _} = Knob.set(:job_labels, %{"theirs" => "1"}, actor: actor(conn))

    for _ <- 1..2 do
      view |> form("#editor") |> render_submit()
      assert has_element?(view, "#editor [role=alert]", "changed")
      assert rows(view) == [{"mine", "1"}, {"also mine", ""}]
    end

    view |> element("#clear") |> render_click()
    assert has_element?(view, "#editor [role=alert]", "changed")
    assert rows(view) == [{"mine", "1"}, {"also mine", ""}]
    assert Knob.get(:job_labels) == %{"theirs" => "1"}

    view |> element("[phx-click=cancel]") |> render_click()
    view |> element("#edit-job_labels") |> render_click()
    assert rows(view) == [{"theirs", "1"}]
  end

  test "a reconnect restores the draft and its revision, so a newer value is safe", %{
    conn: conn
  } do
    {:ok, opened} = Knob.set(:job_labels, %{"a" => "1"}, actor: actor(conn))
    path = @path <> "?edit=job_labels"
    refute conn |> get(path) |> html_response(200) =~ "editor"
    {:ok, _} = Knob.set(:job_labels, %{"a" => "theirs"}, actor: actor(conn))

    # A new process starts, then the browser sends the form that it still shows.
    {:ok, view, _} = live(conn, path)
    assert rows(view) == [{"a", "theirs"}]
    typed = %{"0" => pair("z", "mine"), "1" => pair("a", "")}
    fields = %{"revision" => "#{opened}", "pairs" => typed, "pairs_sort" => ["0", "1"]}
    render_change(view, "recover", %{"knob" => fields})
    assert rows(view) == [{"z", "mine"}, {"a", ""}]

    view |> form("#editor") |> render_submit()
    assert has_element?(view, "#editor [role=alert]", "changed")
    assert rows(view) == [{"z", "mine"}, {"a", ""}]
    assert Knob.get(:job_labels) == %{"a" => "theirs"}

    view |> element("[phx-click=cancel]") |> render_click()
    assert_patch(view, @path)
    refute has_element?(view, "#editor")
  end

  test "a recovered form without a valid opened revision cannot save or restore", %{conn: conn} do
    {:ok, _} = Knob.set(:sweep_seconds, 44, actor: actor(conn))
    {:ok, before} = Knob.Store.read(:sweep_seconds)
    fields = %{"number" => "9"}

    bad =
      for value <- ["", " ", "x", "-1", "1.5", "1x", nil, 1, ["1"], %{}],
          do: %{"revision" => value}

    for params <-
          [%{}, %{"knob" => "x"}, %{"knob" => fields}] ++
            Enum.map(bad, &%{"knob" => Map.merge(fields, &1)}) do
      {:ok, view, _} = live(conn, @path <> "?edit=sweep_seconds")
      render_change(view, "recover", params)

      # Restore first, then type and save, then restore again.
      view |> element("#clear") |> render_click()
      assert has_element?(view, "#editor [role=alert]", "reopen"), inspect(params)
      view |> form("#editor", knob: %{number: "10"}) |> render_change()
      view |> form("#editor") |> render_submit()
      assert has_element?(view, "#editor [role=alert]", "reopen"), inspect(params)
      assert has_element?(view, "#editor input[value='10']")
      view |> element("#clear") |> render_click()
      assert {:ok, ^before} = Knob.Store.read(:sweep_seconds)

      # Reopening reads a valid revision again.
      view |> element("[phx-click=cancel]") |> render_click()
      view |> element("#edit-sweep_seconds") |> render_click()
      view |> form("#editor", knob: %{number: "44"}) |> render_change()
      refute has_element?(view, "#editor [role=alert]")
    end

    {:ok, view, _} = live(conn, @path <> "?edit=sweep_seconds")
    view |> form("#editor", knob: %{number: "45"}) |> render_submit()
    assert Knob.get(:sweep_seconds) == 45
  end

  test "a reconnect does not add a row to an empty list", %{conn: conn} do
    {:ok, view, _} = live(conn, @path <> "?edit=job_labels")
    fields = %{"revision" => "0", "pairs_sort" => ["new"], "pairs_drop" => [""]}
    render_change(view, "recover", %{"knob" => fields})
    assert rows(view) == []
    {:ok, view, _} = live(conn, @path <> "?edit=secret_key_base")
    refute has_element?(view, "#editor")
  end

  test "invalid numbers stay as typed, and malformed input does not end the page", %{conn: conn} do
    view = open(conn)
    render_submit(view, "save", %{"knob" => %{"number" => "5"}})
    view |> element("#edit-sweep_seconds") |> render_click()

    for bad <- ["", "0", "86401", "1.5"] do
      view |> form("#editor", knob: %{number: bad}) |> render_change()
      assert has_element?(view, "#editor [role=alert]", "from 1 to 86400")
      assert has_element?(view, "#editor input[type=number][value='#{bad}']") or bad == ""
    end

    submit(view, %{"number" => ["5"]})
    render_submit(view, "save", %{"knob" => "5"})
    render_submit(view, "save", %{})
    assert has_element?(view, "#editor")

    view |> element("[phx-click=cancel]") |> render_click()
    view |> element("#edit-job_labels") |> render_click()

    for bad <- ["x", ["x"], %{"0" => "x"}, %{"0" => %{"key" => ["x"]}}] do
      submit(view, %{"pairs" => bad})
      assert has_element?(view, "#editor")
    end

    assert Knob.get(:job_labels) == %{}
  end

  test "another editor sees the change without losing unsaved input or overwriting it", %{
    conn: conn
  } do
    first = open(conn)
    second = open(conn)
    for view <- [first, second], do: view |> element("#edit-sweep_seconds") |> render_click()
    second |> form("#editor", knob: %{number: "33"}) |> render_change()
    first |> form("#editor", knob: %{number: "11"}) |> render_submit()
    assert has_element?(second, "#history", "set sweep_seconds")
    assert has_element?(second, "input[value='33']")
    second |> form("#editor") |> render_submit()
    assert has_element?(second, "[role=alert]", "changed")
    assert Knob.get(:sweep_seconds) == 11
    second |> element("[phx-click=cancel]") |> render_click()
    second |> element("#edit-sweep_seconds") |> render_click()
    assert has_element?(second, "input[value='11']")
  end

  test "a revoked session cannot edit in an already connected view", %{conn: conn} do
    http = get(conn, @path)
    {:ok, view, _} = live(http)
    view |> element("#edit-sweep_seconds") |> render_click()
    Accounts.revoke_session(get_session(http, :user_token))
    assert {:error, {:redirect, %{to: "/"}}} = submit(view, %{"number" => "11"})
    assert Knob.get(:sweep_seconds) == 60
  end

  test "demotion prevents a connected editor from opening a value", %{conn: conn} do
    view = open(conn)
    Repo.update_all("users", set: [admin: false])

    assert {:error, {:redirect, %{to: "/"}}} =
             render_click(view, "edit", %{"key" => "job_labels"})
  end

  test "a rejected override survives a cache restart as a repairable revision", %{conn: conn} do
    # Simulate a previous release that allowed a different range.
    http = get(conn, "/")
    admin = http.assigns.current_user
    {:ok, id} = Knob.Store.write(:sweep_seconds, :set, 100_000, admin, 0)
    stop_supervised!(Knob.Cache)
    assert capture_log(fn -> start_supervised!(Knob.Cache) end) =~ "Invalid Knob value"
    assert Knob.get(:sweep_seconds) == 60
    assert Knob.Cache.status(:sweep_seconds) == {id, :invalid}

    view = open(conn)
    assert has_element?(view, "#setting-sweep_seconds", "Stored value is not valid")
    view |> element("#edit-sweep_seconds") |> render_click()
    assert has_element?(view, "#clear")
    view |> form("#editor", knob: %{number: "32"}) |> render_submit()
    assert Knob.get(:sweep_seconds) == 32
    refute has_element?(view, "#setting-sweep_seconds", "Stored value is not valid")

    {revision, :set} = Knob.Cache.status(:sweep_seconds)
    {:ok, _} = Knob.Store.write(:sweep_seconds, :set, "old type", admin, revision)
    capture_log(fn -> Knob.Cache.reconcile() end)
    assert Knob.get(:sweep_seconds) == 32
    assert has_element?(view, "#setting-sweep_seconds", "Stored value is not valid")
    view |> element("#edit-sweep_seconds") |> render_click()
    view |> element("#clear") |> render_click()
    assert Knob.get(:sweep_seconds) == 60
  end

  test "the history shows old and new values only on request", %{conn: conn} do
    admin = get(conn, "/").assigns.current_user
    {:ok, id} = Knob.set(:job_labels, %{"zone" => "synthetic marker"}, actor: admin)
    for n <- 1..10, do: {:ok, _} = Knob.set(:sweep_seconds, n, actor: admin)
    view = open(conn)
    refute has_element?(view, "#change-#{id}")
    render_click(view, "reveal", %{"id" => "#{id}"})
    refute render(view) =~ "synthetic marker"

    view |> element("#older") |> render_click()
    refute has_element?(view, "#older")
    refute render(view) =~ "synthetic marker"
    view |> element("#change-#{id} button") |> render_click()
    assert has_element?(view, "#change-#{id} .change", "From default to")
    assert has_element?(view, "#change-#{id} .change", "synthetic marker")
    view |> element("#change-#{id} button") |> render_click()
    refute render(view) =~ "synthetic marker"

    Repo.update_all("users", set: [admin: false])

    assert {:error, {:redirect, %{to: "/"}}} =
             render_click(view, "reveal", %{"id" => "#{id}"})
  end

  test "database errors while saving do not crash the editor or log the draft", %{conn: conn} do
    view = open(conn)
    view |> element("#edit-job_labels") |> render_click()
    add_pair(view)
    marker = "synthetic-draft-#{Ecto.UUID.generate()}"
    fields = %{"pairs" => %{"0" => %{"key" => "name", "value" => marker}}}
    # Force a database error after encryption, inside the save transaction.
    Repo.query!("ALTER TABLE knob_events ADD CONSTRAINT reject_test CHECK (false) NOT VALID")

    log =
      capture_log(fn ->
        submit(view, fields)
        assert has_element?(view, "[role=alert]", "Could not save")
      end)

    refute log =~ marker
    refute Repo.exists?("secrets")
    refute Repo.exists?("knob_events")
  end

  test "a database failure at connected mount redirects without logging the session token", %{
    conn: conn
  } do
    http = get(conn, @path)
    token = get_session(http, :user_token)
    assert is_binary(token)
    Repo.query!("ALTER TABLE user_sessions RENAME TO unavailable_sessions")

    log =
      capture_log(fn ->
        assert {:error, {:redirect, %{to: "/"}}} = live(http)
      end)

    refute log =~ token
  end

  test "a failed session recheck stops the save without a crash report", %{conn: conn} do
    view = open(conn)
    view |> element("#edit-job_labels") |> render_click()
    add_pair(view)
    marker = "synthetic-recheck-#{Ecto.UUID.generate()}"
    fields = %{"pairs" => %{"0" => %{"key" => "name", "value" => marker}}}
    Repo.query!("ALTER TABLE user_sessions RENAME TO unavailable_sessions")

    log =
      capture_log(fn ->
        assert {:error, {:redirect, %{to: "/"}}} = submit(view, fields)
      end)

    refute log =~ marker
  end

  # Send any fields, with the revision that the open form holds.
  defp submit(view, params) do
    html = view |> render() |> LazyHTML.from_fragment()
    [revision] = html |> LazyHTML.query("[name='knob[revision]']") |> LazyHTML.attribute("value")
    render_submit(view, "save", %{"knob" => Map.put(params, "revision", revision)})
  end

  defp pair(key, value), do: %{"key" => key, "value" => value}
  defp actor(conn), do: get(conn, "/").assigns.current_user

  defp rows(view) do
    inputs = view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query(".pair input")
    values = inputs |> LazyHTML.attribute("value")
    values |> Enum.chunk_every(2) |> Enum.map(&List.to_tuple/1)
  end

  defp remove_pair(view, index) do
    view |> form("#editor") |> render_change(%{"knob" => %{"pairs_drop" => [index]}})
  end

  # The browser sends the button's name and value with the other fields.
  defp add_pair(view) do
    sort = Enum.with_index(rows(view), fn _, i -> to_string(i) end) ++ ["new"]
    view |> form("#editor") |> render_change(%{"knob" => %{"pairs_sort" => sort}})
  end

  defp open(conn) do
    {:ok, view, _} = live(conn, @path)
    view
  end
end
