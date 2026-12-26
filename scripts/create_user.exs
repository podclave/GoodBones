# Local account provisioning only. This command never changes an existing role.
unless Mix.env() == :dev and is_nil(Process.whereis(GoodBones.Supervisor)),
  do: raise("use mix run --no-start in development")

{email, admin} =
  case System.argv() do
    [email] -> {email, false}
    [email, "--admin"] -> {email, true}
    _ -> raise "usage: mix run --no-start scripts/create_user.exs EMAIL [--admin]"
  end

{:ok, result, _} =
  Ecto.Migrator.with_repo(GoodBones.Repo, fn _ ->
    GoodBones.Accounts.create_user(email, admin: admin)
  end)

case result do
  {:ok, _} -> IO.puts(if admin, do: "Created local admin.", else: "Created local user.")
  {:error, _} -> raise "invalid address or account already exists"
end
