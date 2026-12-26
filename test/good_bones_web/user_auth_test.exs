defmodule GoodBonesWeb.UserAuthTest do
  use GoodBonesWeb.ConnCase, async: true
  import GoodBones.AccountFixtures
  import Phoenix.LiveViewTest
  alias GoodBones.{Accounts, Repo}
  alias GoodBonesWeb.UserAuth
  alias Phoenix.LiveView.{Lifecycle, Socket}

  setup :register_and_log_in_user

  defp mount(role, token) do
    socket = %Socket{
      private: %{lifecycle: %Lifecycle{}, live_temp: %{}},
      router: GoodBonesWeb.Router
    }

    UserAuth.on_mount(role, %{}, %{"user_token" => token}, socket)
  end

  # Run the attached hooks as LiveView does before each callback.
  defp stage(socket, :handle_info), do: Lifecycle.handle_info(:message, socket)

  defp stage(socket, :handle_params),
    do: Lifecycle.handle_params(%{}, "http://localhost/", socket)

  defp stage(socket, :handle_event), do: Lifecycle.handle_event("event", %{}, socket)
  defp stage(socket, :handle_async), do: Lifecycle.handle_async(:task, {:ok, nil}, socket)

  @stages [:handle_params, :handle_event, :handle_info, :handle_async]

  test "require_user accepts any signed-in user and redirects the others", %{conn: conn} do
    assert html_response(get(conn, ~p"/"), 200) =~ "Welcome"
    anonymous = get(build_conn(), ~p"/")
    assert redirected_to(anonymous) == "/login"
    assert anonymous.halted
  end

  test "an ordinary user passes :user but not :admin", %{conn: conn, user: user} do
    token = get_session(get(conn, ~p"/"), :user_token)
    assert {:cont, socket} = mount(:user, token)
    assert socket.assigns.current_user.id == user.id
    for stage <- @stages, do: assert({:cont, _} = stage(socket, stage))
    assert {:halt, %{redirected: {:redirect, %{to: "/"}}}} = mount(:admin, token)
    assert {:halt, _} = mount(:user, nil)
  end

  for change <- [:revoked, :disabled, :impersonating] do
    test "an open page stops at each callback after its session is #{change}", %{user: user} do
      {_, token} = sign_in(user(admin: true))
      {:cont, admin} = mount(:admin, token)
      {:cont, any} = mount(:user, token)

      case unquote(change) do
        :revoked -> Accounts.revoke_session(token)
        :disabled -> Repo.update_all("users", set: [enabled: false])
        :impersonating -> {:ok, _} = Accounts.impersonate(token, user.id)
      end

      for socket <- [admin, any], stage <- @stages do
        assert {:halt, %{redirected: {:redirect, %{to: "/"}}}} = stage(socket, stage)
      end
    end
  end

  test "a removed admin cannot open another setting by its URL" do
    admin = user(admin: true)
    {:ok, view, _} = live(signed_in_conn(admin), ~p"/admin/knobs")
    Repo.update!(Ecto.Changeset.change(admin, admin: false))

    assert {:error, {:redirect, %{to: "/"}}} =
             render_patch(view, ~p"/admin/knobs?edit=sweep_seconds")
  end
end
