# Instructions for agents

Good Bones is a starter you copy and adapt, not a library or dependency.
When starting a new application from the starter,
[copy and rename it](docs/getting-started.md#copy-and-rename-the-application)
before the first setup. Once renamed, build directly in your application's
own namespace. The starter's name and example modules are not intended to
remain in your product.

GoodBones is one Phoenix application with one Postgres database.

- Read [docs/conventions.md](docs/conventions.md) before you add a page, a form, a table
  or a job. Read [docs/accounts.md](docs/accounts.md) before you change access, and
  [docs/settings-and-secrets.md](docs/settings-and-secrets.md) before you change Knob,
  secrets or the vault.
- Prepare a checkout with `bin/setup`. After a pull, use `bin/resume`. Start the app with
  `bin/dev`. These scripts require development mode. Leave `MIX_ENV` unset.
  Keep the checkout's private Postgres cluster and vault key in `.local/`. Do not delete them.
- See [Getting started](docs/getting-started.md) for setup, the tour and examples.
  Run all [three checks](docs/getting-started.md#before-you-commit) before you commit.
- Podclave LLC’s code, docs and artwork use [0BSD](LICENSE). Its notice is optional.
  Preserve [third-party licenses and required notices](THIRD_PARTY_NOTICES.md).
- To add a feature, copy the shape of the profile: its
  [context](lib/good_bones/profiles.ex), [schema](lib/good_bones/profiles/profile.ex),
  [page](lib/good_bones_web/live/profile_live.ex) and
  [tests](test/good_bones_web/live/profile_live_test.exs). Test that one user cannot reach
  the records of another, and decide what an impersonating admin can do.
- Use the SQL style of the sign-in and vault code only where one exact statement or
  lock is the point.
- Check access on the server for each write. When an impersonated action needs an
  audit, record the target ID and the admin ID from `current_user.impersonated_by`.
  Keep the sign-in choice in `@sign_in_for` in `GoodBones.Accounts`. Never take it from a form.
- Never log or print secrets, sign-in codes, addresses or Knob values. Never put them in
  job arguments or PubSub messages.
- Change a migration only if it has never run in production. Otherwise add a new one.
- Change the documents in the same commit as the behavior. Use short, plain sentences.
