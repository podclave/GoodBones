defmodule GoodBonesWeb.KnobLive do
  @moduledoc "Edit one declared setting at a time. Show an old value only on request."
  use GoodBonesWeb, {:live_view, log: false}
  alias GoodBones.Knob
  alias GoodBones.Knob.{Cache, Store}
  alias GoodBonesWeb.KnobForm

  @impl true
  def mount(_, _, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(GoodBones.PubSub, "knobs:applied")
    {:ok, socket |> assign(limit: 10, revealed: %{}) |> close(nil) |> refresh()}
  end

  defp refresh(socket) do
    settings =
      for {key, {type, default, help}} <- Knob.declarations() do
        {_, source} = Cache.status(key)
        %{key: key, type: type, default: default, help: help, source: source}
      end

    limit = socket.assigns.limit
    history = Store.history(limit + 1)

    assign(socket,
      settings: settings,
      history: Enum.take(history, limit),
      more?: length(history) > limit
    )
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> redirect(socket, to: ~p"/")
  end

  # The URL names the open setting, never its value. After a reconnect the form is
  # there again, and the browser restores the draft and its original revision.
  @impl true
  def handle_params(params, _, socket) do
    case connected?(socket) && Knob.key(params["edit"]) do
      {:ok, key} -> {:noreply, open(socket, key)}
      _ -> {:noreply, assign(socket, editing: nil, type: nil, draft: nil, form: nil)}
    end
  end

  defp open(%{assigns: %{editing: key}} = socket, key), do: socket

  defp open(socket, key) do
    {type, _, _} = Knob.declarations()[key]
    # Read the revision first. If the value changes in between, the save is refused.
    {revision, _} = Cache.status(key)
    draft = KnobForm.new(type, revision, Knob.get(key))

    socket
    |> assign(editing: key, type: type, draft: draft, notice: nil)
    |> assign_form(KnobForm.changeset(draft, type))
  end

  # Another change must not touch the open form. Its revision stays as it was, so
  # a save that would overwrite a newer value is refused.
  @impl true
  def handle_info({:knob_applied, _, _}, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_event("edit", %{"key" => name}, socket) do
    case Knob.key(name) do
      {:ok, key} ->
        {:noreply, push_patch(socket, to: ~p"/admin/knobs?edit=#{key}", replace: true)}

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("cancel", _, socket), do: {:noreply, leave(socket, nil)}

  # The browser sends every field each time, also when it adds or removes a pair.
  def handle_event("validate", %{"knob" => params}, %{assigns: %{editing: key}} = socket)
      when not is_nil(key) and is_map(params) do
    {:noreply, assign_form(socket, %{changeset(socket, params) | action: :validate})}
  end

  # After a reconnect the browser sends the form as if its first visible control
  # changed. Without any pairs that is the add button, which nobody clicked.
  def handle_event("recover", %{"knob" => %{"pairs_sort" => ["new"]} = params}, socket),
    do: handle_event("validate", %{"knob" => Map.delete(params, "pairs_sort")}, socket)

  def handle_event("recover", %{"knob" => params}, socket) when is_map(params),
    do: handle_event("validate", %{"knob" => params}, socket)

  # Without readable fields there is no opened revision either, so refuse a save.
  def handle_event("recover", _, socket), do: handle_event("validate", %{"knob" => %{}}, socket)

  def handle_event("save", %{"knob" => params}, %{assigns: %{editing: key}} = socket)
      when not is_nil(key) and is_map(params) do
    changeset = changeset(socket, params)

    case Ecto.Changeset.apply_action(changeset, :save) do
      {:ok, draft} ->
        value = KnobForm.value(socket.assigns.type, draft)
        result = Knob.set(key, value, options(socket, draft.revision))
        finish(socket, result, changeset, "Override saved.")

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  def handle_event("clear", _, %{assigns: %{editing: key}} = socket) when not is_nil(key) do
    changeset = socket.assigns.form.source
    revision = Ecto.Changeset.get_field(changeset, :revision)
    finish(socket, Knob.clear(key, options(socket, revision)), changeset, "Default restored.")
  end

  def handle_event("older", _, socket),
    do: {:noreply, socket |> update(:limit, &(&1 + 10)) |> refresh()}

  # Values stay out of the page until the admin asks for them.
  def handle_event("reveal", %{"id" => text}, socket) do
    with [id | _] <- Enum.find(socket.assigns.history, &(to_string(hd(&1)) == text)),
         {:ok, change} <- Knob.reveal(id, actor: socket.assigns.current_user) do
      {:noreply, update(socket, :revealed, &Map.put(&1, id, change))}
    else
      _ -> {:noreply, assign(socket, notice: "Could not show this change.")}
    end
  end

  def handle_event("hide", %{"id" => text}, socket),
    do:
      {:noreply,
       update(socket, :revealed, &Map.reject(&1, fn {id, _} -> to_string(id) == text end))}

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp options(socket, revision), do: [actor: socket.assigns.current_user, expected: revision]

  defp changeset(%{assigns: assigns}, params) do
    draft = %{assigns.draft | revision: opened_revision(params)}
    KnobForm.changeset(draft, assigns.type, params)
  end

  # Only the form knows which revision the admin opened. Never fall back to the
  # current one. Knob refuses nil as stale, for a save and for a restored default.
  defp opened_revision(%{"revision" => text}) when is_binary(text) do
    case Integer.parse(text) do
      {revision, ""} when revision >= 0 -> revision
      _ -> nil
    end
  end

  defp opened_revision(_), do: nil

  defp assign_form(socket, changeset), do: assign(socket, form: to_form(changeset, as: :knob))

  defp finish(socket, {:ok, _}, _, notice), do: {:noreply, socket |> leave(notice) |> refresh()}

  defp finish(socket, {:error, reason}, changeset, _) do
    message =
      case reason do
        :stale -> "This setting changed. Cancel and reopen it before saving."
        :invalid_value -> "Enter an allowed value."
        _ -> "Could not save the change."
      end

    changeset = Ecto.Changeset.add_error(changeset, :base, message)
    {:noreply, assign_form(socket, %{changeset | action: :save})}
  end

  defp leave(socket, notice),
    do: socket |> close(notice) |> push_patch(to: ~p"/admin/knobs", replace: true)

  # Only a save, a restored default or Cancel discards the draft.
  defp close(socket, notice),
    do: assign(socket, editing: nil, type: nil, draft: nil, form: nil, notice: notice)

  defp show_value(:default), do: "default"
  defp show_value(:unavailable), do: "not available"
  defp show_value({:set, value}), do: Jason.encode!(value)

  defp source_label(:set), do: "Override"
  defp source_label(:default), do: "Default"
  defp source_label(:invalid), do: "Invalid override"

  attr :field, Phoenix.HTML.FormField, required: true

  defp field_errors(assigns) do
    ~H"""
    <p :for={{message, _} <- if(used_input?(@field), do: @field.errors, else: [])} role="alert">
      {message}
    </p>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} class="knobs">
      <h1>Runtime settings</h1>
      <p>Changes apply to all nodes that share this database.</p>
      <p :if={@notice} role="status">{@notice}</p>
      <section :for={item <- @settings} id={"setting-#{item.key}"} class="setting">
        <div class="setting-line">
          <div>
            <h2>
              <code>{item.key}</code>
              <span class={"source #{item.source}"}>{source_label(item.source)}</span>
            </h2>
            <p>{item.help}</p>
            <p :if={item.source == :invalid} role="alert">
              Stored value is not valid. Edit it or restore the default.
            </p>
          </div>
          <button
            :if={@editing != item.key}
            type="button"
            class="quiet"
            id={"edit-#{item.key}"}
            phx-click="edit"
            phx-value-key={item.key}
            disabled={@editing != nil}
            aria-label={"Edit #{item.key}"}
          >Edit</button>
        </div>
        <.form
          :if={@editing == item.key}
          for={@form}
          id="editor"
          phx-change="validate"
          phx-auto-recover="recover"
          phx-submit="save"
          autocomplete="off"
        >
          <input type="hidden" name={@form[:revision].name} value={@form[:revision].value} />
          <%= case item.type do %>
            <% :boolean -> %>
              <label>
                Value (default {item.default})
                <select id={@form[:switch].id} name={@form[:switch].name}>
                  {Phoenix.HTML.Form.options_for_select(~w(false true), @form[:switch].value)}
                </select>
              </label>
              <.field_errors field={@form[:switch]} />
            <% :string_map -> %>
              <.inputs_for :let={pair} field={@form[:pairs]}>
                <input type="hidden" name="knob[pairs_sort][]" value={pair.index} />
                <div class="pair">
                  <label>
                    Key<input
                      id={pair[:key].id}
                      name={pair[:key].name}
                      value={pair[:key].value}
                      required
                    />
                  </label>
                  <label>
                    Value<input
                      id={pair[:value].id}
                      name={pair[:value].name}
                      value={pair[:value].value}
                    />
                  </label>
                  <button
                    type="button"
                    class="quiet"
                    name="knob[pairs_drop][]"
                    value={pair.index}
                    phx-click={JS.dispatch("change")}
                    aria-label={"Remove pair #{pair.index + 1}"}
                  >Remove</button>
                </div>
                <.field_errors field={pair[:key]} />
              </.inputs_for>
              <%!-- Without this, removing the last pair would send no pairs at all. --%>
              <input type="hidden" name="knob[pairs_drop][]" />
              <button
                id="add"
                type="button"
                class="quiet"
                name="knob[pairs_sort][]"
                value="new"
                phx-click={JS.dispatch("change")}
              >+ Add pair</button>
              <.field_errors field={@form[:pairs]} />
            <% range -> %>
              <label>
                Value ({range.first}–{range.last}, default {item.default})
                <input
                  id={@form[:number].id}
                  name={@form[:number].name}
                  type="number"
                  value={@form[:number].value}
                  min={range.first}
                  max={range.last}
                  required
                />
              </label>
              <.field_errors field={@form[:number]} />
          <% end %>
          <p :if={error = @form.errors[:base]} role="alert">{elem(error, 0)}</p>
          <div class="actions">
            <button type="submit" phx-disable-with="Saving…">Save</button>
            <button type="button" class="quiet" phx-click="cancel">Cancel</button>
            <button
              :if={item.source != :default}
              id="clear"
              type="button"
              class="reset"
              phx-click="clear"
            >Restore default</button>
          </div>
        </.form>
      </section>
      <h2>Recent changes</h2>
      <p :if={@history == []}>No changes yet.</p>
      <ol id="history">
        <li :for={[id, name, action, actor, time] <- @history} id={"change-#{id}"}>
          <span>{actor} {if action == "set", do: "set", else: "cleared"} <code>{name}</code></span>
          <time>{Calendar.strftime(time, "%b %d, %H:%M UTC")}</time>
          <button
            type="button"
            class="quiet"
            phx-click={if @revealed[id], do: "hide", else: "reveal"}
            phx-value-id={id}
            aria-label={"#{if @revealed[id], do: "Hide", else: "Show"} values of change #{id}"}
          >{if @revealed[id], do: "Hide", else: "Show values"}</button>
          <p :if={change = @revealed[id]} class="change">
            From <code>{show_value(change.from)}</code> to <code>{show_value(change.to)}</code>
          </p>
        </li>
      </ol>
      <button :if={@more?} id="older" type="button" class="quiet" phx-click="older">Older changes</button>
    </Layouts.app>
    """
  end
end
