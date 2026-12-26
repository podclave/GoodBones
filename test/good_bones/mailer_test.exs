defmodule GoodBones.MailerTest do
  use ExUnit.Case, async: true
  alias GoodBones.Mailer

  defmodule IncompleteAdapter do
    use Swoosh.Adapter, required_config: [:missing_option]
    def deliver(_, _), do: raise("unexpected delivery")
  end

  test "startup identifies missing settings without printing provider options" do
    assert_raise RuntimeError, ~r/GoodBones.Mailer :adapter/, fn ->
      Mailer.validate_config!([], "sender@example.invalid")
    end

    assert_raise RuntimeError, ~r/:login_from/, fn ->
      Mailer.validate_config!([adapter: Swoosh.Adapters.Test], "")
    end

    assert_raise RuntimeError, "Invalid GoodBones.Mailer configuration (ArgumentError)", fn ->
      Mailer.validate_config!(
        [adapter: IncompleteAdapter, option: "synthetic detail"],
        "sender@example.invalid"
      )
    end
  end
end
