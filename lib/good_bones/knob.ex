defmodule GoodBones.Knob do
  @moduledoc """
  Application-wide runtime configuration. Reads use local memory. Persisted
  overrides share the central encrypted store. Only declared names are accepted.
  """

  alias GoodBones.{Accounts, Repo}
  alias GoodBones.Knob.{Cache, Store}

  defmodule Change do
    @moduledoc "The decrypted values of one change. Inspecting it, as a crash report does, hides them."
    @derive {Inspect, only: []}
    defstruct [:from, :to]
  end

  @declarations [
    sweep_seconds: {1..86_400, 60, "Seconds between cleanup passes"},
    sweep_batch_size: {1..10_000, 250, "Maximum rows removed per pass"},
    job_labels: {:string_map, %{}, "Example labels with text keys and values"}
  ]
  @definitions Map.new(@declarations)
  @names Map.new(@declarations, fn {key, _} -> {Atom.to_string(key), key} end)

  def declarations, do: @declarations
  def key(name), do: Map.fetch(@names, name)

  def declared?(key), do: Map.has_key?(@definitions, key)

  @doc "Read the local value or the declared default. An unknown key raises KeyError."
  def get(key) do
    {_, default, _} = Map.fetch!(@definitions, key)
    read(key, default)
  end

  @doc """
  Replace the override and return its committed revision. Supply
  `actor: current_user` from the authenticated session. Pass `expected: revision`
  to reject stale edits. Revision zero means the key has never been changed.
  """
  def set(key, value, opts) do
    if valid?(key, value), do: write(key, :set, value, opts), else: {:error, :invalid_value}
  end

  @doc "Restore the declared default. Takes the same options as set/3."
  def clear(key, opts) do
    if declared?(key), do: write(key, :clear, nil, opts), else: {:error, :unknown_key}
  end

  @doc """
  Decrypt the value before and after one change in the history. `actor` must be a
  signed-in admin. Do not log the result.
  """
  def reveal(id, opts) when is_integer(id) do
    if Accounts.admin?(opts[:actor]), do: Store.change(id), else: {:error, :unauthorized}
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, :unavailable}
  end

  # A nested transaction could still roll back after we sent the notification.
  defp write(key, op, value, opts) do
    with false <- Repo.in_transaction?(),
         {:ok, revision} <-
           Store.write(key, op, value, opts[:actor], Keyword.get(opts, :expected, :any)) do
      Cache.committed(key, revision)
      {:ok, revision}
    else
      true -> {:error, :nested_transaction}
      {:error, _} = error -> error
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, :unavailable}
  end

  def valid?(key, value) do
    case Map.fetch(@definitions, key) do
      {:ok, {type, _, _}} -> valid_type?(type, value)
      :error -> false
    end
  end

  @doc false
  # Public, because a type is supported even if no setting uses it now.
  def valid_type?(%Range{} = range, value), do: is_integer(value) and value in range
  def valid_type?(:boolean, value), do: is_boolean(value)

  def valid_type?(:string_map, value) do
    is_map(value) and not is_struct(value) and
      Enum.all?(value, fn {k, v} ->
        is_binary(k) and String.valid?(k) and String.trim(k) != "" and
          is_binary(v) and String.valid?(v)
      end)
  end

  if Mix.env() == :test do
    @doc "Temporarily override a value for this test and tasks it starts."
    def with_override(key, value, fun) do
      unless valid?(key, value), do: raise(ArgumentError, "invalid test override")
      name = {__MODULE__, key}
      old = Process.put(name, {:ok, value})

      try do
        fun.()
      after
        if old, do: Process.put(name, old), else: Process.delete(name)
      end
    end

    defp read(key, default) do
      name = {__MODULE__, key}

      case Enum.find_value([self() | Process.get(:"$callers", [])], fn pid ->
             case Process.info(pid, {:dictionary, name}) do
               {_, {:ok, _} = found} -> found
               _ -> nil
             end
           end) do
        {:ok, value} -> value
        nil -> Cache.read(key, default)
      end
    end
  else
    defp read(key, default), do: Cache.read(key, default)
  end
end
