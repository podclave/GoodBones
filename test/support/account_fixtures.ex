defmodule GoodBones.AccountFixtures do
  import ExUnit.Assertions
  import Phoenix.ConnTest
  alias GoodBones.Accounts
  @endpoint GoodBonesWeb.Endpoint

  def user(opts \\ []) do
    {:ok, user} = Accounts.create_user("user-#{Ecto.UUID.generate()}@example.invalid", opts)
    user
  end

  # The name that generated context tests use.
  def user_scope_fixture, do: user()

  def deliver_mail, do: Oban.drain_queue(queue: :mail)

  def delivered_code do
    deliver_mail()
    take_code()
  end

  # Avoid persisted mail jobs in tests that commit on independent connections.
  def request_inline(user, ip \\ {127, 0, 0, 1}, sign_in_for \\ :existing_users) do
    Oban.Testing.with_testing_mode(:inline, fn ->
      {Accounts.request_code(user.email, nil, ip, sign_in_for), take_code()}
    end)
  end

  defp take_code do
    assert_receive {:email, %Swoosh.Email{text_body: body}}
    [code] = Regex.run(~r/\b[0-9]{6}\b/, body)
    code
  end

  def sign_in(user) do
    challenge = Accounts.request_code(user.email)
    {:ok, token} = Accounts.verify_code(challenge, delivered_code())
    {Accounts.current_user(token), token}
  end

  def signed_in_conn(user) do
    request = post(build_conn(), "/login", %{"email" => user.email})
    response = post(recycle(request), "/login/code", %{"code" => delivered_code()})
    assert redirected_to(response) == "/"
    recycle(response)
  end
end
