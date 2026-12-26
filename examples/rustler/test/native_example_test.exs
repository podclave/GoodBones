defmodule NativeExampleTest do
  use ExUnit.Case, async: true

  test "the function comes from the Rust library" do
    assert {:bit_distance, 2} in NativeExample.module_info(:nifs)
  end

  test "known values" do
    assert NativeExample.bit_distance(<<>>, <<>>) == 0
    assert NativeExample.bit_distance(<<0b1010>>, <<0b0110>>) == 2
    assert NativeExample.bit_distance(<<0, 0>>, <<255, 255>>) == 16
    assert NativeExample.bit_distance("a", "ab") == nil
  end

  test "Rust agrees with the same function in Elixir" do
    for size <- 0..64 do
      left = :crypto.strong_rand_bytes(size)
      right = :crypto.strong_rand_bytes(size)
      expected = for <<bit::1 <- :crypto.exor(left, right)>>, reduce: 0, do: (sum -> sum + bit)

      assert NativeExample.bit_distance(left, right) == expected
    end
  end

  test "an argument of the wrong type raises a normal Elixir error" do
    assert_raise ArgumentError, fn -> NativeExample.bit_distance(1, "a") end
  end
end
