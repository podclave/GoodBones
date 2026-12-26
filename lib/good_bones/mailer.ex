defmodule GoodBones.Mailer do
  use Swoosh.Mailer, otp_app: :good_bones
  import Swoosh.Email

  def validate_config!(
        config \\ Application.get_env(:good_bones, __MODULE__, []),
        sender \\ Application.get_env(:good_bones, :login_from)
      ) do
    adapter = config[:adapter]

    unless is_atom(adapter) and Code.ensure_loaded?(adapter) and
             function_exported?(adapter, :deliver, 2) do
      raise "Configure GoodBones.Mailer :adapter before startup"
    end

    unless is_binary(sender) and String.trim(sender) != "" do
      raise "Configure :good_bones, :login_from before startup"
    end

    # Swoosh validation errors can include the full provider configuration.
    try do
      adapter.validate_config(config)
    rescue
      error -> raise "Invalid GoodBones.Mailer configuration (#{inspect(error.__struct__)})"
    end
  end

  def send_code(recipient, code) do
    new()
    |> from(Application.fetch_env!(:good_bones, :login_from))
    |> to(recipient)
    |> subject("Your sign-in code")
    |> text_body(
      "Your sign-in code is #{code}. Use it within 10 minutes of your request.\n\nIf you did not request this code, ignore this email."
    )
    |> deliver()
  end
end
