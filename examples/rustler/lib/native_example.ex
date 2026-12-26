defmodule NativeExample do
  @moduledoc "One pure function in Rust, called like any other Elixir function."
  use Rustler, otp_app: :native_example, crate: "native_example"

  @doc "Count the bits that differ. Returns nil if the binaries have different sizes."
  @spec bit_distance(binary(), binary()) :: non_neg_integer() | nil
  def bit_distance(_left, _right), do: :erlang.nif_error(:nif_not_loaded)
end
