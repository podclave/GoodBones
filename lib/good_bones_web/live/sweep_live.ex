defmodule GoodBonesWeb.SweepLive do
  @moduledoc "Local walkthrough of BinaryKV expiry and the recurring Oban cleanup job."
  use GoodBonesWeb, :live_view

  import Ecto.Query
  alias GoodBones.{BinaryKV, Recurring, Repo, SweepExpiredKeys}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: schedule_refresh()
    {:ok, socket |> assign(:page_title, "BinaryKV cleanup") |> refresh()}
  end

  @impl true
  def handle_event("sweep", _params, socket) do
    Recurring.ensure_scheduled(SweepExpiredKeys, :wake)
    {:noreply, refresh(socket)}
  end

  def handle_event("add", _params, socket) do
    for n <- 1..5, do: BinaryKV.put("sample:#{n}", %{"n" => n}, ttl: 5)
    {:noreply, refresh(socket)}
  end

  @impl true
  def handle_info(:refresh, socket) do
    schedule_refresh()
    {:noreply, refresh(socket)}
  end

  defp schedule_refresh, do: Process.send_after(self(), :refresh, 2_000)

  defp refresh(socket) do
    jobs =
      from(job in Oban.Job,
        where: job.worker == ^Oban.Worker.to_string(SweepExpiredKeys),
        order_by: [desc: job.id],
        limit: 5,
        select: [:id, :scheduled_at, :state, :meta]
      )
      |> Repo.all()

    [[live, expired]] =
      Repo.query!("""
      SELECT count(*) FILTER (WHERE expires_at IS NULL OR expires_at > now()),
        count(*) FILTER (WHERE expires_at <= now())
      FROM binary_kv
      """).rows

    assign(socket, jobs: jobs, live: live, expired: expired, sample: sample_result())
  end

  # Only show the example we wrote. Never render an arbitrary stored value.
  defp sample_result do
    case BinaryKV.fetch("sample:1") do
      {:ok, value} when value === %{"n" => 1} -> ~s({:ok, %{"n" => 1}})
      {:ok, _} -> "Other value hidden"
      :error -> ":error"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} class="sweep">
      <h1>BinaryKV cleanup</h1>
      <p>
        BinaryKV stores small Elixir values under text keys in Postgres.
        Use it for cached results. Keep secrets out of this unencrypted store.
      </p>

      <h2>Watch a key expire</h2>
      <p>
        Each sample lives for five seconds. Add the samples again to replace the same
        five keys and restart the clock.
      </p>
      <pre><code phx-no-curly-interpolation>BinaryKV.put("sample:1", %{"n" =&gt; 1}, ttl: 5)</code></pre>
      <.button id="add" phx-click="add">Add 5 sample keys</.button>
      <p class="lookup" aria-live="polite">
        <code>BinaryKV.fetch("sample:1")</code>
        <strong><code id="sample-result">{@sample}</code></strong>
      </p>
      <p>
        The lookup returns <code>:error</code> for a missing or expired key.
        At expiry, <code>put_new</code> can claim it again before cleanup.
      </p>

      <h2>Reclaim the space</h2>
      <p>
        Wait for expiry, then wake the recurring Oban job. It removes one batch of
        expired rows across the store and schedules its next pass.
      </p>
      <p id="counts" aria-live="polite">
        <strong id="live">{@live}</strong>
        live rows · <strong id="expired">{@expired}</strong> expired rows
      </p>
      <.button id="sweep" variant="primary" phx-click="sweep" phx-disable-with="Queuing…">Run sweep</.button>

      <section aria-labelledby="recent">
        <h2 id="recent">Cleanup jobs</h2>
        <p :if={@jobs == []} id="empty">Waiting for kickoff.</p>
        <ol id="sweeps" aria-live="polite">
          <li :for={job <- @jobs} id={"job-#{job.id}"} data-passes={job.meta["snoozed"] || 0}>
            <span>{job.meta["snoozed"] || 0} {if job.meta["snoozed"] == 1, do: "pass", else: "passes"}</span>
            <time datetime={DateTime.to_iso8601(job.scheduled_at)}>
              {Calendar.strftime(job.scheduled_at, "%H:%M:%S UTC")}
            </time>
            <span class="state" data-state={job.state}>{job.state}</span>
          </li>
        </ol>
        <p>
          Set the batch size and interval in <.link href={~p"/admin/knobs"}>Runtime settings</.link>.
        </p>
      </section>
      <p class="back"><.link href={~p"/"}>← Home</.link></p>
    </Layouts.app>
    """
  end
end
