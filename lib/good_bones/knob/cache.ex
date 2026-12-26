defmodule GoodBones.Knob.Cache do
  @moduledoc false
  use GenServer
  require Logger
  alias GoodBones.Knob
  alias GoodBones.Knob.Store

  @topic "knobs"

  def start_link(opts) do
    if Keyword.get(opts, :enabled, true),
      do: GenServer.start_link(__MODULE__, [], name: __MODULE__),
      else: :ignore
  end

  def read(key, default) do
    case entry(key) do
      {_, _, :default} -> default
      {_, _, {:set, value}} -> value
    end
  end

  def status(key) do
    {revision, source, _} = entry(key)
    {revision, source}
  end

  defp entry(key) do
    :ets.lookup_element(__MODULE__, key, 2, {0, :default, :default})
  rescue
    # The cache is optional in sandbox tests and briefly absent on restart.
    ArgumentError -> {0, :default, :default}
  end

  def committed(key, id) do
    :ok = Phoenix.PubSub.broadcast(GoodBones.PubSub, @topic, {:knob_changed, key, id})
    GenServer.call(__MODULE__, {:refresh, key, id})
  rescue
    _ in [ArgumentError, MatchError] ->
      Logger.warning("Knob notification failed. Will reconcile.")
  catch
    :exit, _ -> Logger.warning("Knob refresh delayed. Will reconcile.")
  end

  def reconcile, do: GenServer.call(__MODULE__, :reconcile)

  @impl true
  def init(_) do
    :ets.new(__MODULE__, [:named_table, :protected, read_concurrency: true])
    :ok = Phoenix.PubSub.subscribe(GoodBones.PubSub, @topic)
    refresh_all()
    schedule()
    {:ok, nil}
  end

  defp schedule, do: Process.send_after(self(), :tick, :timer.minutes(1))

  @impl true
  def handle_info(:tick, state) do
    refresh_all()
    schedule()
    {:noreply, state}
  end

  def handle_info({:knob_changed, key, id}, state) when is_integer(id) do
    refresh(key, id)
    {:noreply, state}
  end

  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def handle_call({:refresh, key, id}, _, state) do
    refresh(key, id)
    {:reply, :ok, state}
  end

  def handle_call(:reconcile, _, state) do
    refresh_all()
    {:reply, :ok, state}
  end

  defp refresh_all, do: Enum.each(Knob.declarations(), fn {key, _} -> refresh(key, :all) end)

  defp refresh(key, hint) do
    previous = entry(key)
    {current, _, active} = previous

    if Knob.declared?(key) and (hint == :all or hint > current) do
      # Even a rejected override has a real revision that the editor must be able to replace.
      next =
        case Store.read(key) do
          {:ok, {id, :default}} -> {id, :default, :default}
          {:ok, {id, {:set, _} = value}} -> {id, :set, value}
          {:error, {:invalid, id}} -> {id, :invalid, active}
        end

      {id, source, _} = next

      if id >= current and next != previous do
        if source == :invalid,
          do: Logger.warning("Invalid Knob value for #{key}. Keeping local value.")

        :ets.insert(__MODULE__, {key, next})

        Phoenix.PubSub.local_broadcast(
          GoodBones.PubSub,
          "knobs:applied",
          {:knob_applied, key, id}
        )
      end
    end
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] ->
      Logger.warning("Knob refresh failed. Will retry.")
  end
end
