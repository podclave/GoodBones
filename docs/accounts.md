# Accounts

## Sign-in and sessions

There are no default accounts. In development, use `scripts/create_user.exs`. It
refuses an address that exists and never promotes a user. In production, create the
first admin from a [trusted console](deployment.md#check-the-deployment) with
`GoodBones.Accounts.create_user(email, admin: true)`.

1. The browser sends an address and gets the same redirect in all cases. An
   encrypted cookie holds a random challenge. When the limits allow a new request,
   the request and its Oban job commit together. The job contains only a random request ID.
2. The `mail` worker makes one attempt to send a six-digit code. Enabled users can
   get mail. A new address can get mail only with [self-registration](#self-registration).
   Disabled accounts get none. After a delivery failure, request a new code.
3. The code works once, in that browser, within ten minutes of the request. It
   creates a session in the same transaction.

A request stores digests of the challenge, code, source and address, the enabled user's
ID if known, the request time and the failure count. During self-registration it also
holds a new address for a short time. A session row stores only a digest of its token.

A session ends 14 days after sign-in, and use does not extend it. The browser cookie has
the same lifetime, so closing the browser does not sign the user out. **Sign out** deletes
the session and disconnects its live pages. `GoodBones.Accounts.Cleanup` runs each minute.
It removes expired sessions and old sign-in requests.

## Manage users

Grant admin access only to people you trust to deploy code. In the starter,
every admin can use [hot patches](hot-patches.md) to add temporary modules and
replace running application modules. The server checks the admin session again
on each apply. An impersonating admin cannot use this page.

An admin finds, creates and changes accounts at `/admin/users`. Code uses
`GoodBones.Accounts.Admin`. Each change checks the admin's session again and writes an
`account_events` row in the same transaction. The page shows the newest events.

| Action | Effect |
| --- | --- |
| New user | The user can sign in at once. The app sends no invitation. An existing account never changes. |
| End sessions | Ends every session that acts as the user, including an impersonation. The user can sign in again at once. |
| Disable | The same, and the user cannot sign in until an admin enables the account. |
| Enable | The user can sign in again. The old sessions do not come back. |

An admin cannot disable their own account, and changes run one at a time, so one enabled
admin always remains. **End other sessions** on your own row keeps the current one. There
is no action to change a role or to delete an account. An account often owns records that
must stay, so disable it. To give someone another role, use a trusted console and record
why.

If you set `users.enabled` to false in SQL, access stops, but the sessions stay and work
again after you enable the account. Use the actions above.

**End sessions** and **Disable** leave pending codes in place. A disabled user cannot
use one, but an unexpired code can work after **Enable**. To cancel pending codes,
see [how to clear the limits](#limits). That also removes the address's counts.

### Limits

| Limit | Value |
| --- | --- |
| Requests from one source | 8 in 15 minutes and 100 in a day, also for unknown addresses |
| Requests from one source for one address | 3 in 15 minutes and 10 in a day, at least one minute apart |
| Requests for one address | 30 in a day |
| Wrong codes for one address from one source | 5 in 10 minutes and 10 in a day |
| Wrong codes for one address | 10 in 10 minutes and 30 in a day |

A source is one IPv4 address or one IPv6 /64 network. Behind a proxy, the app must
know the real client address. Production does not start until you [say where it comes
from](deployment.md#client-address).

A wrong code counts from the time of its request. "A day" is the last 24 hours, and a
correct code does not reset a count.

Know what these limits do not do:

- Someone with many sources can make 30 guesses a day for one address. That is a chance
  of about 1 in 33,000 a day. They can also use up the shared limits, so that the user
  cannot sign in for up to a day. Three sources are enough for that. Sessions that are
  already open continue.
- Many people behind one office or mobile network share its limits. If yours do, raise
  the numbers for the source in `GoodBones.Accounts.LoginCode`.

The browser never sees that a limit was reached. The app logs `Sign-in refused: too many
wrong codes for one address` and `Sign-in code not sent: request limit reached`, without
the address or the source. Alert on them. If your accounts are valuable, add a second
factor or limits at the edge.

If someone blocks a user in this way, clear the limits of that one address from a
[trusted console](deployment.md#check-the-deployment):

```sh
/app/bin/good_bones rpc ':ok = GoodBones.Accounts.clear_sign_in_limits("user@example.com")'
```

This deletes that address's request rows and cancels its pending codes. The user must
request a new code. Other addresses keep their codes and counts. Deleted rows no longer
count toward the shared source limits. An attacker can block the address again, so stop the
source at the edge. The address appears in your shell history.

### Protect a page

| Kind | Any signed-in user | Admins only |
| --- | --- | --- |
| Controller | `plug :require_user` | `plug :require_admin` |
| LiveView | `on_mount: [{GoodBonesWeb.UserAuth, :user}]` | `on_mount: [{GoodBonesWeb.UserAuth, :admin}]` |

The router has a scope for each. The two `on_mount` hooks check access again before
each `handle_params`, `handle_event`, `handle_info` and `handle_async`. Each check is one
small query, so a page that gets many messages also makes many queries. If the database
does not answer, the page closes. A LiveView in a signed-in scope needs both the plug and
the hook. For a write that needs an admin,
also call `Accounts.admin?(user, lock: true)` in the transaction, as Knob does.

## Self-registration

By default, any enabled account can sign in, including one created while registration
was open. To let new people join, change one line at the top of
[`GoodBones.Accounts`](../lib/good_bones/accounts.ex), rebuild and deploy.

```elixir
@sign_in_for :anyone          # the default is :existing_users
```

This choice is compiled into each node. `GoodBones.Accounts.sign_in_for()` reports it.
No environment variable or runtime setting changes it. Use the default arguments of
`request_code` and `verify_code` in web code. Tests pass the policy explicitly to cover
both choices.

A new address uses the same sign-in form. Its first correct code creates an enabled,
ordinary user and the session in one transaction. If the address already has a user, that
user keeps their role, and a disabled user stays disabled. The browser sees the same
responses for both choices.

A node checks its own choice at request and verification. After a deploy back to
`:existing_users`, a queued job can still send mail, but a new node cannot create an
account with an earlier code. An old node can still do so until it stops. The request
row holds a new address until use, delivery failure or cleanup after about 15 minutes.

With `:anyone`, a stranger can cause a code to be sent to any address. The limits above
apply, so add your own protection at the edge or with your mail provider.

## Impersonation

An admin sees the app as the user sees it, and both identities stay available
to your code. Use `current_user` for authorization. During impersonation it is
the target. `current_user.impersonated_by` identifies the admin for display and audit.

`user_sessions.user_id` stays with the original admin. The nullable
`impersonated_user_id` identifies the target. Revoking the admin's session
also ends impersonation. The target's own sessions are independent.
Starting impersonation and returning both rotate the token, disconnect old
LiveViews and preserve the original expiry.

Requests require an active admin owner and an enabled, non-admin target.
The server refuses a second impersonation. Only `POST /logout` can return
to the owner, after checking the session, admin flag and account status again.
Explicit revocation always signs out.

Each start, return and revocation writes an `account_events` row in its transaction. An
impersonation that only expires writes none. The app does not record what the admin does
as the user, so store both IDs in your own audit rows where that matters.

For **My profile**, the admin sees the target's profile but cannot change it.
The LiveView checks the session before each event. `GoodBones.Profiles` trusts the
user supplied by the caller and refuses impersonated saves. It does not lock or
recheck the session during a save. Make this choice for each feature.

## Mail

Development keeps mail in memory and has no mailbox page, so that people who can open
a preview cannot read the codes. `bin/dev` in a terminal gives you a console: `mail.()`
prints the latest email. Tests use the Swoosh test adapter. For production, configure
`GoodBones.Mailer` with a [Swoosh adapter](https://hexdocs.pm/swoosh) and its options, and
add the API client that it needs. Replace the `api_client: false` setting in production
if the adapter needs a client. Startup checks the adapter, its required settings and
that the sender is nonblank. Verify delivery separately. Keep credentials out of source control.

To sign in locally without mail, use `DEV_LOGIN_CODE` as in the [local setup](getting-started.md#run-it).
Other builds ignore it.
