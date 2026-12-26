defmodule GoodBonesWeb.HotPatchLiveTest do
  use GoodBonesWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import GoodBones.AccountFixtures
  alias GoodBonesWeb.{ErrorHTML, ErrorJSON, UserAuth}

  @path "/admin/hot-patches"
  @source """
  defmodule TemporaryDetail do
    def text, do: "Temporary HTML"
  end
  defmodule GoodBonesWeb.ErrorHTML do
    use GoodBonesWeb, :html
    def render(_, _), do: TemporaryDetail.text()
  end
  defmodule GoodBonesWeb.ErrorJSON do
    def render(_, _), do: %{errors: %{detail: "Temporary JSON"}}
  end
  """

  test "one field and one submit show a verified row for each module and node" do
    {:ok, view, _} = live(signed_in_conn(user(admin: true)), @path)
    assert has_element?(view, "#patch-form textarea[name='patch[source]']")
    assert has_element?(view, "#patch-form button", "Apply")
    refute has_element?(view, "#patch-form select, #patch-form input:not([type=hidden])")
    assert render(view) =~ to_string(node())

    on_exit(fn ->
      for m <- [ErrorHTML, ErrorJSON], do: assert(:code.soft_purge(m))
      assert :ok = :code.atomic_load([ErrorHTML, ErrorJSON])
      :code.delete(TemporaryDetail)
      assert :code.soft_purge(TemporaryDetail)
    end)

    submit(view, @source)
    assert has_element?(view, "[role=status]", "Verified every module")
    assert has_element?(view, "#patch-nodes tr", ~r/TemporaryDetail.*Temporary · .*Verified/s)

    for m <- [ErrorHTML, ErrorJSON] do
      assert has_element?(view, "#patch-nodes tbody tr", ~r/#{inspect(m)}.*#{node()}.*Verified/s)
    end

    assert ErrorHTML.render("404.html", %{}) == "Temporary HTML"
    assert ErrorJSON.render("404.json", %{}) == %{errors: %{detail: "Temporary JSON"}}
    refute render(view) =~ "Temporary JSON"
  end

  test "invalid input stays editable and blocked modules show their own results" do
    {:ok, view, _} = live(signed_in_conn(user(admin: true)), @path)
    submit(view, @source <> "1 + 1")
    assert has_element?(view, "[role=alert]", "complete module definitions")
    assert has_element?(view, "textarea", "1 + 1")
    refute has_element?(view, "#patch-nodes")

    submit(view, String.replace(@source, "def render(_, _), do: %{", "def other(_, _), do: %{"))
    assert has_element?(view, "[role=alert]", "No modules were loaded")
    assert has_element?(view, "#patch-nodes tr", ~r/ErrorHTML.*Skipped/s)
    assert has_element?(view, "#patch-nodes tr", ~r/ErrorJSON.*Missing public functions/s)
    assert has_element?(view, "#patch-nodes tr", ~r/TemporaryDetail.*Absent.*Skipped/s)
    assert :code.which(TemporaryDetail) == :non_existing
    assert ErrorHTML.render("404.html", %{}) == "Not Found"
  end

  test "signed-out, ordinary and impersonating users cannot open the editor", %{conn: conn} do
    assert redirected_to(get(conn, @path)) == "/login"
    ordinary = user()
    assert get(signed_in_conn(ordinary), @path).status == 403
    admin = signed_in_conn(user(admin: true))
    acting = post(admin, "/admin/users/#{ordinary.id}/impersonate")
    assert get(recycle(acting), @path).status == 403
  end

  test "the editor distinguishes build settings from generated modules" do
    {:ok, view, _} = live(signed_in_conn(user(admin: true)), @path)

    for {path, message} <- [
          {"lib/good_bones_web/controllers/page_html.ex", "build settings"},
          {"lib/good_bones/accounts/login_code.ex", "build settings"},
          {"lib/good_bones/profiles/profile.ex", "extra modules"}
        ] do
      submit(view, File.read!(path))
      assert has_element?(view, "[role=alert]", message)
      refute has_element?(view, "#patch-nodes")
    end
  end

  test "a revoked session cannot submit from an open editor" do
    conn = signed_in_conn(user(admin: true))
    {:ok, view, _} = live(conn, @path)
    GoodBones.Accounts.revoke_session(get_session(get(conn, ~p"/"), :user_token))
    assert {:error, {:redirect, %{to: "/"}}} = submit(view, @source)
    assert ErrorHTML.render("404.html", %{}) == "Not Found"
  end

  describe "patching the access checks of already open pages" do
    setup do
      on_exit(fn ->
        assert :code.soft_purge(UserAuth)
        assert :ok = :code.atomic_load([UserAuth])
        assert :code.soft_purge(UserAuth)
      end)

      {:ok, editor, _} = live(signed_in_conn(user(admin: true)), @path)
      %{editor: editor, source: File.read!("lib/good_bones_web/user_auth.ex")}
    end

    test "a stricter check stops the next save", %{editor: editor, source: source} do
      owner = user()
      {:ok, profile, _} = live(signed_in_conn(owner), ~p"/profile")
      submit(editor, String.replace(source, "Accounts.current?(user)", "false"))
      assert has_element?(editor, "#patch-nodes tr", ~r/UserAuth.*Verified/s)

      assert {:error, {:redirect, %{to: "/"}}} =
               render_submit(profile, "save", %{"profile" => %{"display_name" => "Blocked"}})

      refute GoodBones.Profiles.get_profile(owner).display_name
    end

    test "the same pages follow two replacements without losing a draft", %{
      editor: editor,
      source: source
    } do
      {:ok, profile, _} = live(signed_in_conn(user()), ~p"/profile")
      {:ok, settings, _} = live(signed_in_conn(user(admin: true)), "/admin/knobs")
      render_change(form(profile, "#profile-form", profile: %{display_name: "Draft"}))

      for version <- [1, 2] do
        marker = "Access check #{version}"

        patch =
          String.replace(
            source,
            "if allowed?, do: {:cont, socket}",
            ~s|if allowed?, do: {:cont, LiveView.put_flash(socket, :info, "#{marker}")}|
          )

        submit(editor, patch)
        assert has_element?(editor, "#patch-nodes tr", ~r/UserAuth.*Verified/s)
        send(profile.pid, {:profile_changed, nil})
        send(settings.pid, {:knob_applied, :sweep_seconds, version})
        for view <- [profile, settings], do: assert(has_element?(view, "#flash-info", marker))
        assert has_element?(profile, "#profile_display_name[value=Draft]")

        assert render_click(settings, "older") =~ marker

        assert render_change(profile, "validate", %{"profile" => %{"display_name" => "Draft"}}) =~
                 marker
      end
    end
  end

  defp submit(view, source) do
    view |> form("#patch-form", patch: %{source: source}) |> render_submit()
  end
end
