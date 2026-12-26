# In the console of bin/dev, mail.() shows the latest local email.
mail = fn ->
  case Swoosh.Adapters.Local.Storage.Memory.all() do
    [latest | _] -> IO.puts(latest.text_body)
    [] -> IO.puts("No mail yet. Try again in a few seconds.")
  end
end
