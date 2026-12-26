defmodule GoodBonesWeb.HotPatchLive do
  @moduledoc "Apply trusted application source and show what each node reports."
  use GoodBonesWeb, {:live_view, log: false}
  alias GoodBones.HotPatch

  @impl true
  def mount(_, _, socket) do
    if connected?(socket), do: Process.flag(:sensitive, true)

    {:ok,
     assign(socket,
       page_title: "Hot patches",
       targets: HotPatch.targets(),
       form: patch_form(""),
       status: nil,
       rows: [],
       error: nil
     )}
  end

  @impl true
  def handle_event("apply", %{"patch" => %{"source" => source}}, socket)
      when is_binary(source) and byte_size(source) <= 65_536 do
    case HotPatch.apply(socket.assigns.current_user, source) do
      {:ok, {status, rows}} ->
        {:noreply,
         assign(socket,
           targets: HotPatch.targets(),
           error: nil,
           status: status,
           rows: rows,
           form: patch_form(if(status == :blocked, do: source, else: ""))
         )}

      {:error, :forbidden} ->
        {:noreply, redirect(socket, to: ~p"/")}

      {:error, reason} ->
        {:noreply,
         assign(socket, status: nil, rows: [], error: message(reason), form: patch_form(source))}
    end
  end

  def handle_event(_, _, socket),
    do: {:noreply, assign(socket, status: nil, rows: [], error: message(:source))}

  # Replace the browser field after submit, even if both server forms are empty.
  # Source travels only on Apply, never on each keystroke.
  defp patch_form(source) do
    to_form(%{"source" => source}, as: :patch, id: "patch-#{System.unique_integer([:positive])}")
  end

  defp message(:source), do: "Enter module source up to 64 KiB."

  defp message(:definitions),
    do: "Paste only complete module definitions, without nested modules or load hooks."

  defp message(:generated_modules),
    do: "The source generates extra modules. Use a release for this change."

  defp message(:compile_context),
    do:
      "The compiler cannot use build settings or running app state. Use a release for this change."

  defp message(:duplicate), do: "Define each module only once."

  defp message(:protected_module),
    do: "Use a new module name or replace an application module outside the patch tool."

  defp message(:compiler_unavailable), do: "The compiler did not respond. No modules were loaded."
  defp message(:in_progress), do: "Another patch is in progress."
  defp message(:warnings), do: "Fix the compiler warnings before applying."
  defp message({_, line}) when is_integer(line), do: "Check the source near line #{line}."
  defp message(_), do: "Compilation failed. Check the source."

  defp running(:unknown), do: "Unknown"
  defp running(%{kind: :release}), do: "Release"
  defp running(%{kind: :absent}), do: "Absent"
  defp running(%{kind: :occupied}), do: "Outside application"

  defp running(%{kind: kind, digest: digest}) do
    label = if kind == :temporary, do: "Temporary", else: "Patched"
    label <> " · " <> Base.encode16(binary_part(digest, 0, 6), case: :lower)
  end

  defp outcome(:missing_functions), do: "Missing public functions"
  defp outcome(:busy), do: "Old code in use"

  defp outcome(result),
    do: result |> to_string() |> String.replace("_", " ") |> String.capitalize()

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} class="patches">
      <h1>Hot patches</h1>
      <p>
        Admins can deploy code. Apply only trusted source. A restart loads the release
        code and leaves previous data changes in place.
      </p>
      <p>Connected nodes · {Enum.join(@targets, ", ")}</p>
      <.form
        for={@form}
        id="patch-form"
        phx-submit="apply"
        phx-auto-recover="ignore"
        method="post"
        autocomplete="off"
      >
        <label for={@form[:source].id}>Module source</label>
        <textarea
          id={@form[:source].id}
          name={@form[:source].name}
          rows="12"
          placeholder="Paste complete module definitions to add temporary modules or replace application code."
          spellcheck="false"
          autocapitalize="off"
          autocomplete="off"
          maxlength="65536"
          required
        >{@form[:source].value}</textarea>
        <.button variant="primary" type="submit" phx-disable-with="Applying…">Apply</.button>
      </.form>
      <p :if={@error} role="alert">{@error}</p>
      <section :if={@rows != []}>
        <p :if={@status == :ok} role="status">Verified every module on all targeted nodes.</p>
        <p :if={@status == :blocked} role="alert">Checks failed. No modules were loaded.</p>
        <p :if={@status == :partial} role="alert">
          Could not verify every module. A node that timed out may still change.
        </p>
        <table id="patch-nodes">
          <thead>
            <tr>
              <th>Module</th><th>Node</th><th>Running code</th><th>Result</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={row <- @rows}>
              <td>{inspect(row.module)}</td>
              <td>{row.node}</td>
              <td>
                {running(row.state)}
                <span :if={row.state != :unknown and row.state.old_processes}> · Old code in use</span>
              </td>
              <td>{outcome(row.outcome)}</td>
            </tr>
          </tbody>
        </table>
      </section>
    </Layouts.app>
    """
  end
end
