defmodule GoodBonesWeb.ProfileLive do
  @moduledoc "Edit your own profile. `GoodBones.Profiles` decides who can save."
  use GoodBonesWeb, :live_view
  alias GoodBones.Profiles

  @impl true
  def mount(_, _, socket) do
    user = socket.assigns.current_user

    if connected?(socket) and is_nil(user.impersonated_by),
      do: Profiles.NotifyChange.subscribe(user)

    profile = Profiles.get_profile(user)

    {:ok,
     socket
     |> assign(page_title: "My profile", time_zones: Profiles.time_zones())
     |> assign_profile(profile)}
  end

  @impl true
  def handle_info({:profile_changed, stamp}, socket) do
    %{profile: opened, current_user: user} = socket.assigns

    # A late notice can arrive after this tab has saved again. Keep the draft.
    if stamp != opened.updated_at and Profiles.get_profile(user) != opened do
      {:noreply, assign(socket, stale?: true)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("validate", %{"profile" => params}, socket) when is_map(params) do
    changeset = Profiles.change_profile(socket.assigns.profile, params)
    {:noreply, assign(socket, form: to_form(changeset, action: :validate))}
  end

  def handle_event("save", %{"profile" => params}, socket) when is_map(params) do
    case Profiles.update_profile(socket.assigns.current_user, params) do
      {:ok, profile} ->
        {:noreply, socket |> assign_profile(profile) |> put_flash(:info, "Profile saved.")}

      {:error, :impersonating} ->
        {:noreply, put_flash(socket, :error, "Only the user can change this profile.")}

      {:error, changeset} ->
        {:noreply, socket |> clear_flash() |> assign(form: to_form(changeset))}
    end
  end

  defp assign_profile(socket, profile) do
    form = to_form(Profiles.change_profile(profile))
    assign(socket, profile: profile, stale?: false, form: form)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} class="account">
      <.header>
        My profile
        <:subtitle>Your home page uses this name and time zone.</:subtitle>
      </.header>

      <%= if @current_user.impersonated_by do %>
        <p id="read-only">You can see this profile, but only the user can change it.</p>
        <.list>
          <:item title="Display name">{@profile.display_name || "Not set"}</:item>
          <:item title="Time zone">{@profile.time_zone}</:item>
        </.list>
      <% else %>
        <p :if={@stale?} id="profile-changed" role="status">
          Your profile changed elsewhere. <.link href={~p"/profile"}>Reload</.link>
          to see the saved version and discard your edits.
        </p>
        <.form for={@form} id="profile-form" phx-change="validate" phx-submit="save">
          <.input
            field={@form[:display_name]}
            label="Display name (optional)"
            autocomplete="name"
            maxlength="80"
            phx-debounce="300"
          />
          <.input
            field={@form[:time_zone]}
            type="select"
            label="Time zone"
            options={@time_zones}
          />
          <.button variant="primary" phx-disable-with="Saving…">Save</.button>
        </.form>
      <% end %>
      <p class="back"><.link href={~p"/"}>← Home</.link></p>
    </Layouts.app>
    """
  end
end
