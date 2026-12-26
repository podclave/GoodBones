defmodule GoodBones.RetryPolicy do
  @moduledoc "Capped linear delay for hard failures, in seconds."

  def seconds(attempt) when is_integer(attempt), do: min(max(attempt, 1) * 5, 300)
end
