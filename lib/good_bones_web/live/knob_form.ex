defmodule GoodBonesWeb.KnobForm do
  @moduledoc """
  The unsaved draft of one setting. It lives only in the editor and has no table.
  `GoodBones.Knob` checks the value again when it writes.
  """
  use GoodBones.Schema
  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    # The revision that the user opened. A save against a newer one is refused.
    field :revision, :integer
    field :number, :integer, redact: true
    field :switch, :boolean, redact: true

    embeds_many :pairs, Pair, primary_key: false, on_replace: :delete do
      field :key, :string, default: "", redact: true
      field :value, :string, default: "", redact: true
    end
  end

  def new(type, revision, value), do: put(%__MODULE__{revision: revision}, type, value)

  defp put(draft, %Range{}, value), do: %{draft | number: value}
  defp put(draft, :boolean, value), do: %{draft | switch: value}

  defp put(draft, :string_map, value),
    do: %{draft | pairs: for({k, v} <- Enum.sort(value), do: %__MODULE__.Pair{key: k, value: v})}

  def value(%Range{}, draft), do: draft.number
  def value(:boolean, draft), do: draft.switch
  def value(:string_map, draft), do: Map.new(draft.pairs, &{&1.key, &1.value})

  def changeset(draft, type, params \\ %{})

  def changeset(draft, %Range{} = range, params) do
    message = "Enter a whole number from #{range.first} to #{range.last}."

    draft
    |> cast(params, [:number], message: fn _, _ -> message end)
    |> validate_required(:number, message: message)
    |> validate_inclusion(:number, range, message: message)
  end

  def changeset(draft, :boolean, params) do
    message = "Choose true or false."

    draft
    |> cast(params, [:switch], message: fn _, _ -> message end)
    |> validate_required(:switch, message: message)
  end

  def changeset(draft, :string_map, params) do
    changeset =
      draft
      |> cast(params, [])
      |> cast_embed(:pairs,
        with: &pair/2,
        sort_param: :pairs_sort,
        drop_param: :pairs_drop,
        invalid_message: "Check the form fields."
      )

    keys = for %{key: key} <- get_field(changeset, :pairs), key not in [nil, ""], do: key

    if keys == Enum.uniq(keys),
      do: changeset,
      else: add_error(changeset, :pairs, "Use each key only once.")
  end

  # Keep blanks exactly as typed. A blank value is allowed, a blank key is not.
  # `validate_required` would follow `empty_values` here and accept the blank key.
  defp pair(pair, params) do
    changeset = cast(pair, params, [:key, :value], empty_values: [])

    if String.trim(get_field(changeset, :key) || "") == "",
      do: add_error(changeset, :key, "Enter a nonblank key."),
      else: changeset
  end
end
