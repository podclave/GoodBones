defmodule GoodBonesWeb.UserLive do
  @moduledoc "Find and manage accounts. `GoodBones.Accounts.Admin` checks and records each change."
  use GoodBonesWeb, {:live_view, log: false}
  alias GoodBones.Accounts
  alias GoodBones.Accounts.Admin
  alias GoodBonesWeb.UserAuth

  @impl true
  def mount(_, _, socket) do
    {:ok, assign(socket, page_title: "Users", search: "", page: 1, form: nil)}
  end

  @impl true
  def handle_params(params, _, socket),
    do: {:noreply, socket |> assign(page: page(params["page"])) |> refresh()}

  defp page(text) do
    case Integer.parse(text || "") do
      {page, ""} when page in 1..100_000 -> page
      _ -> 1
    end
  end

  defp refresh(%{assigns: assigns} = socket) do
    %{entries: entries, more?: more?} = Admin.list_users(assigns.search, assigns.page)
    assign(socket, entries: entries, more?: more?, events: Admin.events())
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> redirect(socket, to: ~p"/")
  end

  # The search text stays out of the URL, because it is often an address.
  @impl true
  def handle_event("search", %{"search" => text}, socket) when is_binary(text),
    do: {:noreply, socket |> assign(search: text) |> push_patch(to: ~p"/admin/users")}

  def handle_event("new", _, socket),
    do: {:noreply, assign_form(socket, Accounts.new_user_changeset(%{}))}

  def handle_event("cancel", _, socket), do: {:noreply, assign(socket, form: nil)}

  def handle_event("validate", %{"user" => params}, socket) when is_map(params) do
    changeset = Accounts.new_user_changeset(params)
    {:noreply, assign_form(socket, %{changeset | action: :validate})}
  end

  def handle_event("create", %{"user" => params}, socket) when is_map(params) do
    case Admin.create_user(socket.assigns.current_user, params) do
      {:error, %Ecto.Changeset{} = changeset} -> {:noreply, assign_form(socket, changeset)}
      {:ok, _} -> {:noreply, socket |> assign(form: nil) |> done("User created.")}
      {:error, reason} -> {:noreply, failed(socket, reason)}
    end
  end

  def handle_event(action, %{"id" => id}, socket)
      when action in ~w(disable enable end_sessions) and is_binary(id) do
    actor = socket.assigns.current_user

    {result, notice} =
      case action do
        "disable" -> {Admin.disable(actor, id), "User disabled and signed out."}
        "enable" -> {Admin.enable(actor, id), "User enabled."}
        "end_sessions" -> {Admin.end_sessions(actor, id), "Sessions ended."}
      end

    case result do
      {:ok, ended} ->
        UserAuth.disconnect(ended)
        {:noreply, done(socket, notice)}

      {:error, reason} ->
        {:noreply, failed(socket, reason)}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp assign_form(socket, changeset), do: assign(socket, form: to_form(changeset))
  defp done(socket, notice), do: socket |> clear_flash() |> put_flash(:info, notice) |> refresh()

  defp failed(socket, reason) do
    message =
      case reason do
        :own_account -> "You cannot disable your own account."
        :not_found -> "This user does not exist."
        _ -> "Could not save the change."
      end

    socket |> clear_flash() |> put_flash(:error, message) |> refresh()
  end

  defp role(user), do: if(user.admin, do: "Admin", else: "User")

  defp describe("create_user"), do: "created user"
  defp describe("create_admin"), do: "created admin"
  defp describe("disable"), do: "disabled"
  defp describe("enable"), do: "enabled"
  defp describe("end_sessions"), do: "ended the sessions of"
  defp describe("impersonation_start"), do: "started to impersonate"
  defp describe("impersonation_return"), do: "stopped impersonating"
  defp describe("impersonation_revoke"), do: "lost the session that impersonated"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} class="users">
      <.header>
        Users
        <:actions>
          <.button :if={!@form} id="new" variant="primary" phx-click="new">New user</.button>
        </:actions>
      </.header>

      <.form :if={@form} for={@form} id="user-form" phx-change="validate" phx-submit="create">
        <.input field={@form[:email]} type="email" label="Email address" maxlength="254" required />
        <.input
          field={@form[:admin]}
          type="checkbox"
          label="Admin, with authority to deploy code through hot patches"
        />
        <p>The user can sign in with a code at once. No invitation is sent.</p>
        <.button variant="primary" phx-disable-with="Saving…">Create user</.button>
        <.button type="button" phx-click="cancel">Cancel</.button>
      </.form>

      <form id="search" phx-change="search" phx-submit="search">
        <.input
          name="search"
          type="search"
          label="Find by email address"
          value={@search}
          phx-debounce="300"
        />
      </form>

      <p :if={@entries == []}>No users found.</p>
      <ul id="users">
        <li :for={%{user: user} = entry <- @entries} id={"user-#{user.id}"}>
          <div>
            <strong>{user.email}</strong>
            <span>
              {role(user)}{if user.id == @current_user.id, do: " · You"}{if !user.enabled,
                do: " · Disabled"} · {entry.sessions} live {if entry.sessions == 1,
                do: "session",
                else: "sessions"}
            </span>
            <span :for={email <- entry.impersonated_by} class="impersonated">
              Impersonated now by {email}
            </span>
          </div>
          <div class="row-actions">
            <.form
              :if={user.enabled and not user.admin}
              for={%{}}
              action={~p"/admin/users/#{user.id}/impersonate"}
              method="post"
            >
              <.button aria-label={"Impersonate #{user.email}"}>Impersonate</.button>
            </.form>
            <.button
              :if={
                entry.impersonated_by != [] or
                  entry.sessions > if(user.id == @current_user.id, do: 1, else: 0)
              }
              phx-click="end_sessions"
              phx-value-id={user.id}
              data-confirm={"End the #{if user.id == @current_user.id, do: "other "}sessions of #{user.email}?"}
              aria-label={"End sessions of #{user.email}"}
            >{if user.id == @current_user.id, do: "End other sessions", else: "End sessions"}</.button>
            <.button
              :if={user.enabled and user.id != @current_user.id}
              phx-click="disable"
              phx-value-id={user.id}
              data-confirm={"Disable #{user.email} and end all their sessions?"}
              aria-label={"Disable #{user.email}"}
            >Disable</.button>
            <.button
              :if={!user.enabled}
              phx-click="enable"
              phx-value-id={user.id}
              aria-label={"Enable #{user.email}"}
            >Enable</.button>
          </div>
        </li>
      </ul>
      <nav :if={@page > 1 or @more?} class="pages" aria-label="Pages">
        <.link :if={@page > 1} patch={~p"/admin/users?page=#{@page - 1}"}>← Previous</.link>
        <span>Page {@page}</span>
        <.link :if={@more?} patch={~p"/admin/users?page=#{@page + 1}"}>Next →</.link>
      </nav>

      <h2>Recent account changes</h2>
      <ol id="events">
        <li :for={%{event: event} = row <- @events} id={"event-#{event.id}"}>
          <span>
            {row.actor || event.actor_id || "Console"} {describe(event.action)} {row.target ||
              event.target_id}
          </span>
          <time>{Calendar.strftime(event.inserted_at, "%b %d, %H:%M UTC")}</time>
        </li>
      </ol>
    </Layouts.app>
    """
  end
end
