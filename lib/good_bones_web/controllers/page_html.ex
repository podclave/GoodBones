defmodule GoodBonesWeb.PageHTML do
  use GoodBonesWeb, :html
  @local_routes Application.compile_env(:good_bones, :local_routes, false)

  @doc """
  The first page after sign-in. Only local admins see the development walkthrough.
  """
  def home(assigns) do
    assigns = Map.put_new(assigns, :local_routes, @local_routes)
    assigns = Map.put(assigns, :walkthrough, assigns.local_routes and assigns.current_user.admin)

    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} class="account">
      <h1>{if name = @profile.display_name, do: "Hello, #{name}", else: "Welcome"}</h1>
      <p>
        <time>{Calendar.strftime(@local_time, "%A, %B %-d, %H:%M")}</time> ({@profile.time_zone})
      </p>
      <p :if={@current_user.impersonated_by}>
        You have this user’s access. Use <strong>Return to admin</strong> to end impersonation.
      </p>
      <p :if={@local_routes and not @walkthrough}>
        GoodBones is the foundation of this app: accounts, runtime settings, encrypted
        secrets and background jobs, on Phoenix and Postgres.
      </p>
      <section>
        <h2>{if @walkthrough, do: "Development walkthrough", else: "Your account"}</h2>
        <p :if={@walkthrough} id="sign-in-policy">
          {sign_in_policy()} Codes expire in ten minutes and work only in the same browser.
          The app limits requests and guesses.
        </p>
        <nav aria-label="Your account">
          <a href={~p"/profile"}>
            My profile
            <span :if={@walkthrough}>
              Save your name and time zone in LiveView. Open two tabs.
              Start a draft in one and save a change in the other.
              The first tab shows a notice and keeps your draft.
            </span>
            <span :if={!@walkthrough}>Your display name and time zone</span>
          </a>
        </nav>
      </section>
      <section :if={@current_user.admin} id="administration">
        <h2>Administration</h2>
        <nav aria-label="Administration">
          <a href={~p"/admin/users"}>
            Users
            <span :if={@walkthrough}>
              Impersonate a user, check their read-only profile and return to see the audit
              trail. You can also create users, end sessions and disable accounts.
            </span>
            <span :if={!@walkthrough}>Create and disable accounts, end sessions, impersonate</span>
          </a>
          <a href={~p"/admin/knobs"}>
            Runtime settings
            <span :if={@walkthrough}>
              Override a cleanup setting with Knob. Try Show values in Recent changes,
              then edit again to restore the default.
            </span>
            <span :if={!@walkthrough}>Change a setting without a deploy, and see its history</span>
          </a>
          <a href={~p"/admin/oban"}>
            Oban <span>Manage background jobs and queues</span>
          </a>
          <%!-- A plain path, because this route does not exist in production. --%>
          <a :if={@walkthrough} href="/admin/sweep">
            BinaryKV cleanup
            <span>Watch a key expire, then wake the Oban job that removes expired rows.</span>
          </a>
          <a href={~p"/admin/hot-patches"}>
            Hot patches
            <span>Apply trusted source in memory and check each node. Admins can deploy code.</span>
          </a>
        </nav>
        <details :if={@walkthrough}>
          <summary>Secrets and the vault</summary>
          <p>
            Use Knob for application-wide settings, including sensitive values that admins
            manage on purpose. Knob stores each override in the encrypted vault. Every admin
            can reveal current and past overrides. Never put sensitive values in defaults
            because defaults live in source code.
          </p>
          <p>
            For a secret tied to one record, use <code>GoodBones.Secrets</code> and give
            the secret a purpose.
            Your table keeps its ID. The vault key stays outside Postgres.
            See <code>docs/settings-and-secrets.md</code> for key rotation.
          </p>
        </details>
      </section>
      <footer :if={@local_routes}>
        Brought to you by <a href="https://podclave.com">Podclave</a>
      </footer>
    </Layouts.app>
    """
  end

  defp sign_in_policy do
    policy_text = %{
      anyone: "New users can sign up on their first sign-in.",
      existing_users: "Only existing users can sign in."
    }

    Map.fetch!(policy_text, GoodBones.Accounts.sign_in_for())
  end
end
