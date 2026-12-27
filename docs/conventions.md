# Conventions

## Web pages

The web layer has the usual Phoenix layout: `use GoodBonesWeb, :controller`, `:html`
or `:live_view`, verified routes with `~p`, `CoreComponents` and `Layouts.app`. Start
each page with:

```heex
<Layouts.app flash={@flash} current_user={@current_user}>
```

Start from **My profile**, a small feature that people use:

| File | What it shows |
| --- | --- |
| [Migration](../priv/repo/migrations/20261225000006_create_profiles.exs) | A required owner, a unique index and `:text` columns |
| [`Profile`](../lib/good_bones/profiles/profile.ex) | A schema, and a changeset with only the fields that a user can change |
| [`Profiles`](../lib/good_bones/profiles.ex) | A context that takes `current_user` and checks who can save |
| [`ProfileLive`](../lib/good_bones_web/live/profile_live.ex) | A page with one form |
| [Context tests](../test/good_bones/profiles_test.exs) and [page tests](../test/good_bones_web/live/profile_live_test.exs) | Bad values, another user, impersonation and a lost session |

Keep these rules when you copy it:

- **The owner comes from the server.** Pass `current_user` to each context function, and
  find records through its ID. Never `cast` a `user_id`, and never trust one from the
  browser. If a URL contains a record ID, look for that ID and the owner together.
- **Put the route in the correct group** of the [router](../lib/good_bones_web/router.ex):
  `live_session :user` or `live_session :admin`.
- **Decide what an impersonating admin can do.** `current_user` is then the target, so
  the admin sees the target's records and, by default, can change them. A profile refuses
  the change in its context. If your feature allows it, record
  `current_user.impersonated_by`.
- **Check access on each write.** The LiveView hook checks the session before an event.
  `Profiles` takes the owner from that user and refuses impersonated writes. For an
  admin change, check and lock the session again [in the transaction](accounts.md#protect-a-page).
- **Decide what happens to the records of a deleted user.** A profile has no value without
  its user, so it uses `on_delete: :delete_all`. For records that matter, use `:restrict`,
  so that Postgres refuses to delete their owner. Normally, [disable the
  user](accounts.md#manage-users) and delete nothing.
- **Styles are plain CSS**, in `assets/css/app.css`. There is no Tailwind and no icon set.
- **JSON needs its own pipeline**, with the authentication that your clients use. The
  browser session has no protection against cross-site requests in a pipeline without
  `protect_from_forgery`.

The Phoenix generators also work, and follow the ownership rules through `:scopes` in
`config/config.exs`. Their owner uses `:restrict`. They do not decide the impersonation
rule for you. Do not run `mix phx.gen.auth`, because this app has its own
[sign-in](accounts.md).

## LiveView forms

For a LiveView form with a draft, keep the draft on the server and build
the form from a changeset.

1. Use the changeset of the schema, as `ProfileLive` does. If the form does not match one table, write a
   small form-only `embedded_schema` with its own changeset.
   `GoodBonesWeb.KnobForm` is an example, with a list of key and value pairs.
2. Assign `to_form(changeset)` and render it with `<.form>`, `@form[:field]` and
   `<.inputs_for>`. Give the form an `id`.
3. On `phx-change`, build the changeset again from the original data and the new
   params, and set `action: :validate`. On `phx-submit`, use `apply_action` or the
   Repo. If it fails, assign the returned changeset. It keeps what the user typed.
4. Show errors only for fields that `used_input?` accepts, so an empty new row does
   not start with an error.
5. In `handle_info`, update the page but not the form. Replace the form only after
   a successful save or a cancel. The last save wins for a profile. Where an overwrite
   would be harmful, keep the revision that the user opened and check it on save,
   as the runtime settings editor does.

LiveView can restore a form after a lost connection or a deploy, because the browser
still has the fields. This works only if the new page renders the same form again.
Put the ID or name of the open item in the URL with `push_patch`, but never the
draft. Keep the opened revision in a hidden field, so that it returns with the
draft. A full page reload, or a closed tab, still discards the draft.

For rows, use `cast_embed` with `sort_param` and `drop_param`. The add and remove
buttons are then form inputs, so each click also sends the other fields. If the list
can be empty, recovery can send the add button too. See `recover` in `KnobLive`.
`cast` turns empty text into `nil`. If a blank is a real value, pass
`empty_values: []` and check required fields yourself.

Plain controller forms, such as sign-in, do not need this. The
[hot patch editor](hot-patches.md) sends source only on **Apply** and
turns off automatic form recovery.

## Database

Start each application schema with `use GoodBones.Schema`. New migrations get
matching defaults from `config/config.exs`.

Write features with schemas, changesets and Ecto queries, as `GoodBones.Profiles` does.
Sign-in, the vault, Knob and BinaryKV use SQL text instead, because one exact statement, its locks and its clock are what makes them correct. Do not copy that
style for ordinary data.

| Convention | Reason |
| --- | --- |
| Random UUID (version 4) keys, also as a database default | A node, a job or plain SQL can create an ID. IDs do not reveal the number or the age of the rows. |
| `:timestamptz` columns, `:utc_datetime_usec` fields | Each value is one exact moment in UTC, whatever the time zone of the connection. |
| `:text` columns, **never `:string`** | In a migration, `:string` means `varchar(255)`. In Postgres that is not faster than `text`, and 255 is an arbitrary limit. |
| An advisory lock for migrations | Concurrent runs wait for each other, and `CREATE INDEX CONCURRENTLY` still works. It needs a [direct connection](deployment.md#database). |

In schemas, keep `field :name, :string`. It is the Ecto type for all text. If a
length matters, check it with `validate_length` in the changeset. If other code
can also write the column, add a named check constraint:

```elixir
create constraint(:products, :name_length, check: "char_length(name) BETWEEN 1 AND 200")
```

Some tables are different on purpose:

- Event tables such as `account_events` and `knob_events` have ordered numeric IDs,
  because their order matters.
- `binary_kv`, `user_sessions` and `vault_checks` use their natural key.
- Oban owns its tables and types. Each Oban upgrade that needs a change gets a new
  migration.

The generators follow these rules through the templates in `priv/templates`. Compare
those with Phoenix's own when you upgrade Phoenix. Migrations read the defaults each
time they run. Keep those defaults stable and specify exceptions in new migrations.
After a migration has reached production, do not edit it. Add a new one.

PostgreSQL 14 is the minimum. Development was tested with PostgreSQL 18. Local scripts
and CI use installed server tools. An existing cluster needs its original major version.

## Background jobs

Jobs use Oban's standard open-source engine. Admins can open **Oban** at
`/admin/oban` to inspect jobs and queues. An impersonating admin has no access.
Job details include arguments, metadata and errors. Keep sensitive data out of all three.

The dashboard is read-only. [Oban Web](https://hexdocs.pm/oban_web/limiting_access.html)
sets permissions at mount. Some components can write directly, without the parent
LiveView's session check. Oban Web has no hook to [lock the admin session](accounts.md#protect-a-page)
in each write transaction. This is why job changes and queue controls are off.

[Oban Met](https://hexdocs.pm/oban_met/Oban.Met.html) starts with Oban and checks
job counts every second. By default, the database role must be able to create or
replace the Postgres function `oban_count_estimate`.

Keep these rules:

- **A job can run twice.** Each minute Lifeline checks jobs still executing after
  five minutes. It makes them available again if attempts remain, even if the old
  run is alive. It discards jobs out of attempts. Sign-in mail and account cleanup
  each have one attempt. Make each worker safe to repeat.
- **Give each worker a `timeout/1`** of at most half of those five minutes.
- **`unique:` checks individual inserts.** The standard engine uses an advisory lock
  and a query. A lock conflict can return a conflict without a job ID. `insert_all`
  ignores uniqueness and a retry can bring a duplicate back. Enforce a required
  invariant with a unique index on the application data.
- Queue limits apply per node. Each node runs up to two mail jobs and one maintenance
  job at a time.
- Insert a job in the same transaction as the data that it needs. Put IDs in its
  arguments, not personal data.
- The pruner removes finished jobs in batches with a maximum age setting of one day.

### Debounced work

The [profile notice](profile-notices.md) waits for three quiet seconds.
Each change moves the deadline of the unclaimed job for that profile.
If a worker has already claimed it, the next change schedules a follow-up.
The job carries only the profile ID.

### Recurring work

`GoodBones.Recurring` schedules one unfinished job for each worker in its list.
`SweepExpiredKeys` is the example:

- `ensure_scheduled/2` takes a lock in Postgres, so nodes that start together create
  one job. Always use it. Do not insert the worker directly.
- The job does one bounded pass and returns `{:snooze, seconds}`, so the same row
  continues.
- Each minute, cron queues a repair. It replaces a lost job, restores the retry
  allowance and cancels extra jobs unless they are executing. Extra runs can finish.
  Only `:wake` advances a scheduled pass. It leaves retry delays in place.
- The pass itself takes a second lock. Two runs can overlap, but only one deletes rows.
  The list alone does not give this protection.

To add recurring work, copy the worker, give its lock a new name and add the worker to
`@workers`. Use this pattern when an admin must change the interval or start a pass at
once. For other periodic work, add a small worker to the `crontab` in `config/config.exs`,
as `GoodBones.Accounts.Cleanup` does. The **BinaryKV cleanup** page is local to development
and tests. The recurring worker and the two cleanup settings also run in production.

## BinaryKV

Use BinaryKV for a cached report, a marker or a short-lived claim. If you need
to search or join on a value, give it a table and a column. Values are
unencrypted, so keep secrets in the vault.

- Keys are 1 to 1,024 bytes of UTF-8 text. A value is one Erlang term of at most 1 MiB
  when encoded. Functions, ports and compressed data are refused.
- A write replaces the value and the deadline. Without `ttl:` an entry does not
  expire. Postgres checks the deadline, so an expired key is free immediately, and the
  cleanup job only recovers the space.
- `put_new/3` lets one caller win. `fetch/1` tells a stored `nil` from a missing key.
- Use text for names inside a value. An atom must already exist in the VM that reads
  it, or the read raises.
- Never store bytes from a user as an Erlang term.
