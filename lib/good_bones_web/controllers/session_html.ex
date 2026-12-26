defmodule GoodBonesWeb.SessionHTML do
  use GoodBonesWeb, :html

  def new(assigns) do
    ~H"""
    <Layouts.app flash={@flash} class="login">
      <h1>Sign in</h1>
      <p>Enter your email address to request a one-time code.</p>
      <.form for={%{}} action={~p"/login"} id="request-code">
        <label for="email">Email address</label>
        <input id="email" name="email" type="email" autocomplete="email" maxlength="254" required />
        <button>Send code</button>
      </.form>
    </Layouts.app>
    """
  end

  def code(assigns) do
    ~H"""
    <Layouts.app flash={@flash} class="login">
      <h1>Check your email</h1>
      <p>
        If this address can sign in, you will receive a six-digit code. Use it in this browser within 10 minutes of your request.
      </p>
      <.form for={%{}} action={~p"/login/code"} id="verify-code">
        <label for="code">Sign-in code</label>
        <input
          id="code"
          name="code"
          type="text"
          inputmode="numeric"
          pattern="[0-9]{6}"
          maxlength="6"
          autocomplete="one-time-code"
          required
        />
        <p :if={@invalid} role="alert">Invalid or expired code. Try again or request a new code.</p>
        <button>Sign in</button>
      </.form>
      <p><a href={~p"/login"}>Request a new code</a> after one minute.</p>
    </Layouts.app>
    """
  end
end
