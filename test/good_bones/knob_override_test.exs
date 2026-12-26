defmodule GoodBones.KnobOverrideTest do
  use ExUnit.Case, async: true
  alias GoodBones.Knob

  test "test overrides nest, follow tasks and stay out of unrelated processes" do
    parent = self()

    Knob.with_override(:sweep_seconds, 7, fn ->
      assert Knob.get(:sweep_seconds) == 7
      assert Task.await(Task.async(fn -> Knob.get(:sweep_seconds) end)) == 7
      spawn(fn -> send(parent, {:outside, Knob.get(:sweep_seconds)}) end)
      assert_receive {:outside, 60}

      assert_raise RuntimeError, fn ->
        Knob.with_override(:sweep_seconds, 9, fn ->
          assert Knob.get(:sweep_seconds) == 9
          raise "stop"
        end)
      end

      assert Knob.get(:sweep_seconds) == 7
    end)

    assert Knob.get(:sweep_seconds) == 60
    assert_raise ArgumentError, fn -> Knob.with_override(:sweep_seconds, 0, fn -> :ok end) end
  end
end
