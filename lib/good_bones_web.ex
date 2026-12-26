defmodule GoodBonesWeb do
  @moduledoc """
  The standard Phoenix entry point: `use GoodBonesWeb, :controller`, `:html`,
  `:live_view`, `:live_component`, `:router`, `:channel` or `:verified_routes`.

  This code runs for each module that uses it. Keep it to imports, uses and aliases.
  """

  def static_paths, do: ~w(assets)

  def router do
    quote do
      use Phoenix.Router, helpers: false

      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  def channel do
    quote do
      use Phoenix.Channel
    end
  end

  def controller do
    quote do
      use Phoenix.Controller, formats: [:html, :json]
      import Plug.Conn

      unquote(verified_routes())
    end
  end

  # `use GoodBonesWeb, {:live_view, log: false}` keeps form values out of the log.
  def live_view(opts \\ []) do
    quote do
      use Phoenix.LiveView, unquote(opts)

      unquote(html_helpers())
    end
  end

  def live_component do
    quote do
      use Phoenix.LiveComponent

      unquote(html_helpers())
    end
  end

  def html do
    quote do
      use Phoenix.Component

      import Phoenix.Controller,
        only: [get_csrf_token: 0, view_module: 1, view_template: 1]

      unquote(html_helpers())
    end
  end

  defp html_helpers do
    quote do
      import Phoenix.HTML
      import GoodBonesWeb.CoreComponents

      alias Phoenix.LiveView.JS
      alias GoodBonesWeb.Layouts

      unquote(verified_routes())
    end
  end

  def verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: GoodBonesWeb.Endpoint,
        router: GoodBonesWeb.Router,
        statics: GoodBonesWeb.static_paths()
    end
  end

  defmacro __using__({which, opts}) when is_atom(which), do: apply(__MODULE__, which, [opts])
  defmacro __using__(which) when is_atom(which), do: apply(__MODULE__, which, [])
end
