defmodule GoodBonesWeb.Layouts do
  @moduledoc "The HTML document and the frame of each page."
  use GoodBonesWeb, :html

  @doc "Start each page with this. It shows the account header and flash messages."
  attr :flash, :map, required: true
  attr :current_user, :any, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <main class={@class}>
      <.account_header current_user={@current_user} />
      {render_slot(@inner_block)}
    </main>
    <.flash_group flash={@flash} />
    """
  end

  attr :current_user, :any, required: true

  defp account_header(assigns) do
    ~H"""
    <header class="account-header">
      <.link href={~p"/"}><strong>GoodBones</strong></.link>
      <%= if @current_user do %>
        <.form for={%{}} action={~p"/logout"} method="post">
          <button class="sign-out" type="submit">
            {if @current_user.impersonated_by, do: "Return to admin", else: "Sign out"}
          </button>
        </.form>
        <aside :if={@current_user.impersonated_by} id="impersonation" role="status">
          <strong>Impersonating {@current_user.email}</strong>
          <span>Admin account · {@current_user.impersonated_by.email}</span>
        </aside>
        <span :if={!@current_user.impersonated_by} class="identity">Signed in as {@current_user.email}</span>
      <% end %>
    </header>
    """
  end

  attr :flash, :map, required: true

  def flash_group(assigns) do
    ~H"""
    <div id="flash-group" class="flash-group" aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />
      <.flash
        id="disconnected"
        kind={:error}
        title="Connection lost"
        phx-disconnected={
          show(".phx-client-error #disconnected, .phx-server-error #disconnected")
          |> JS.remove_attribute("hidden", to: "#disconnected")
        }
        phx-connected={hide("#disconnected") |> JS.set_attribute({"hidden", ""}, to: "#disconnected")}
        hidden
      >
        Trying to reconnect…
      </.flash>
    </div>
    """
  end

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={get_csrf_token()} />
        <.live_title default="GoodBones" suffix=" · GoodBones" phx-no-format>{assigns[:page_title]}</.live_title>
        <link rel="icon" href="data:," />
        <link phx-track-static rel="stylesheet" href={~p"/assets/css/app.css"} />
        <script defer phx-track-static src={~p"/assets/js/app.js"}>
        </script>
      </head>
      <body>
        {@inner_content}
      </body>
    </html>
    """
  end
end
