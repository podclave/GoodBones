defmodule GoodBones.Accounts.LoginCode do
  @moduledoc "Browser-bound sign-in requests. The mail queue receives only a random row ID."
  use Oban.Worker, queue: :mail, max_attempts: 1
  require Logger
  alias GoodBones.{Accounts, Mailer, Repo}

  # `new?` lets the code create a user if the address has none.
  def request(email, previous, ip, new?) do
    source = mac("source", :inet.ntoa(rate_limit_source(ip)))
    address = mac("address", email || "")
    challenge = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    id = Ecto.UUID.bingenerate()
    dev = development_verifier(id)
    new_email = if new?, do: email

    {:ok, handle} =
      Repo.transact(fn ->
        # Serialize admission per source and per address on all nodes, including unknown
        # addresses. The sorted order prevents a deadlock.
        for key <- Enum.sort([source, address]), do: lock(key)

        result =
          Repo.query!(
            """
            INSERT INTO login_codes (id, user_id, source_hash, address_hash, challenge_hash, code_hash, email, requested_at)
            SELECT $1, (SELECT id FROM users WHERE email=$2 AND enabled), $3, $4, $5, $6,
              CASE WHEN NOT EXISTS (SELECT 1 FROM users WHERE email=$7) THEN $7 END, now()
            FROM (
              SELECT source_hash=$3 AS same_source, address_hash=$4 AS same_address,
                now() - requested_at AS age
              FROM login_codes
              WHERE (source_hash=$3 OR address_hash=$4) AND requested_at > now() - interval '1 day'
            ) recent
            HAVING count(*) FILTER (WHERE same_source AND age < interval '15 minutes') < 8
              AND count(*) FILTER (WHERE same_source) < 100
              AND count(*) FILTER (WHERE same_source AND same_address AND age < interval '1 minute') = 0
              AND count(*) FILTER (WHERE same_source AND same_address AND age < interval '15 minutes') < 3
              AND count(*) FILTER (WHERE same_source AND same_address) < 10
              AND count(*) FILTER (WHERE same_address) < 30
            """,
            [
              id,
              email,
              source,
              address,
              :crypto.hash(:sha256, challenge),
              dev,
              new_email
            ],
            log: false
          )

        cond do
          result.num_rows == 1 ->
            if is_nil(dev), do: Oban.insert!(new(%{id: Ecto.UUID.load!(id)}))
            {:ok, challenge}

          is_binary(previous) and pending?(previous, address) ->
            {:ok, previous}

          true ->
            # The browser sees no difference. Name neither the source nor the address.
            Logger.warning("Sign-in code not sent: request limit reached")
            {:ok, challenge}
        end
      end)

    handle
  end

  defp lock(<<key::signed-64, _::binary>>),
    do: Repo.query!("SELECT pg_advisory_xact_lock($1)", [key], log: false)

  # Dual-stack listeners can report an IPv4 peer as an IPv4-mapped IPv6 address.
  defp rate_limit_source({0, 0, 0, 0, 0, 0xFFFF, _, _} = ip),
    do: :inet.ipv4_mapped_ipv6_address(ip)

  defp rate_limit_source({a, b, c, d, _, _, _, _}), do: {a, b, c, d, 0, 0, 0, 0}
  defp rate_limit_source(ip), do: ip

  defp pending?(handle, address) do
    Repo.query!(
      "SELECT 1 FROM login_codes WHERE challenge_hash=$1 AND address_hash=$2",
      [:crypto.hash(:sha256, handle), address],
      log: false
    ).num_rows == 1
  end

  # Stop well before Oban's lifeline treats the job as orphaned.
  @impl true
  def timeout(_job), do: 60_000

  # No provider work on the HTTP path. Only the first claim can send mail.
  @impl true
  def perform(%Oban.Job{args: %{"id" => request_id}}) do
    id = Ecto.UUID.dump!(request_id)
    code = random_code()

    result =
      Repo.query!(
        """
        UPDATE login_codes c SET code_hash=$2
        FROM login_codes r LEFT JOIN users u ON u.id=r.user_id OR u.email=r.email
        WHERE c.id=$1 AND r.id=c.id AND coalesce(u.enabled, r.email IS NOT NULL)
          AND c.challenge_hash IS NOT NULL AND c.code_hash IS NULL
          AND c.requested_at > now() - interval '10 minutes'
        RETURNING coalesce(u.email, r.email)
        """,
        [id, verifier(id, code)],
        log: false
      )

    case result.rows do
      [] ->
        :ok

      [[email]] ->
        if delivered?(email, code) do
          :ok
        else
          consume(id)
          {:cancel, "Sign-in email delivery failed"}
        end
    end
  end

  # Never log provider messages, response bodies or exception arguments.
  defp delivered?(email, code) do
    case Mailer.send_code(email, code) do
      {:ok, _} ->
        true

      _ ->
        Logger.warning("Sign-in email delivery failed")
        false
    end
  rescue
    error ->
      Logger.warning("Sign-in email delivery failed (#{inspect(error.__struct__)})")
      false
  catch
    kind, _ ->
      Logger.warning("Sign-in email delivery failed (#{kind})")
      false
  end

  # Called within the session transaction. A user row may not exist yet, so lock the
  # address. Simultaneous guesses then cannot race the shared limits.
  def redeem(challenge, code, new?) do
    hash = :crypto.hash(:sha256, challenge)

    with [[address]] <-
           Repo.query!("SELECT address_hash FROM login_codes WHERE challenge_hash=$1", [hash],
             log: false
           ).rows,
         _ = lock(address),
         [[id, user, email, source, expected]] <- redeemable(hash, new?),
         {_, true} <- {:attempts, attempts_left?(address, source)} do
      if is_binary(code) and byte_size(code) == 6 and
           Plug.Crypto.secure_compare(verifier(id, code), expected) do
        consume(id)
        Accounts.ensure_enabled(user, email)
      else
        Repo.query!("UPDATE login_codes SET failures=failures+1 WHERE id=$1", [id], log: false)
        :error
      end
    else
      {:attempts, false} ->
        # Repeated lines mean that someone guesses codes. Name neither side.
        Logger.warning("Sign-in refused: too many wrong codes for one address")
        :error

      _ ->
        :error
    end
  end

  # A row holds an email only if the address was new and could join at the request.
  defp redeemable(hash, new?) do
    Repo.query!(
      """
      SELECT c.id, u.id, c.email, c.source_hash, c.code_hash
      FROM login_codes c LEFT JOIN users u ON u.id=c.user_id OR u.email=c.email
      WHERE c.challenge_hash=$1 AND c.code_hash IS NOT NULL
        AND coalesce(u.enabled, c.email IS NOT NULL AND $2)
        AND c.requested_at > now() - interval '10 minutes'
      FOR UPDATE OF c
      """,
      [hash, new?],
      log: false
    ).rows
  end

  defp attempts_left?(address, source) do
    # One source cannot consume the entire shared allowance for an address.
    Repo.query!(
      """
      SELECT 1 FROM (
        SELECT failures, source_hash=$2 AS same_source,
          requested_at > now() - interval '10 minutes' AS current
        FROM login_codes WHERE address_hash=$1 AND requested_at > now() - interval '1 day'
      ) recent
      HAVING sum(failures) FILTER (WHERE current) < 10
        AND sum(failures) FILTER (WHERE current AND same_source) < 5
        AND sum(failures) < 30 AND sum(failures) FILTER (WHERE same_source) < 10
      """,
      [address, source],
      log: false
    ).num_rows == 1
  end

  defp consume(id) do
    Repo.query!(
      "UPDATE login_codes SET challenge_hash=NULL, code_hash=NULL, email=NULL WHERE id=$1",
      [id],
      log: false
    )
  end

  @doc false
  # Wait for requests and guesses for this address, then forget them.
  def clear(email) do
    address = mac("address", email)

    {:ok, _} =
      Repo.transact(fn ->
        lock(address)
        Repo.query!("DELETE FROM login_codes WHERE address_hash=$1", [address], log: false)
        {:ok, nil}
      end)

    :ok
  end

  @doc "Clear unused codes and addresses. Keep the counts for the daily limits."
  def prune do
    Repo.query!("""
    UPDATE login_codes SET challenge_hash=NULL, code_hash=NULL, email=NULL
    WHERE requested_at <= now() - interval '15 minutes' AND challenge_hash IS NOT NULL
    """)

    Repo.query!("DELETE FROM login_codes WHERE requested_at <= now() - interval '1 day'")
  end

  defp verifier(id, code), do: mac("code", [id, code])

  defp mac(scope, value) do
    key =
      Application.fetch_env!(:good_bones, GoodBonesWeb.Endpoint)
      |> Keyword.fetch!(:secret_key_base)

    :crypto.mac(:hmac, :sha256, key, ["login:", scope, ":", value])
  end

  if Mix.env() == :dev do
    # A fixed code for local work. Its row needs no mail.
    defp development_verifier(id) do
      case System.get_env("DEV_LOGIN_CODE") do
        value when value in [nil, ""] ->
          nil

        value ->
          if Regex.match?(~r/\A[0-9]{6}\z/, value),
            do: verifier(id, value),
            else: raise("DEV_LOGIN_CODE needs six digits")
      end
    end
  else
    defp development_verifier(_), do: nil
  end

  defp random_code do
    <<n::20, _::4>> = :crypto.strong_rand_bytes(3)
    if n < 1_000_000, do: String.pad_leading(Integer.to_string(n), 6, "0"), else: random_code()
  end
end
