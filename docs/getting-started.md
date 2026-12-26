# Getting started with GoodBones

To try GoodBones, [run it](#run-it) and [take the tour](#take-a-tour).
For your own application, [copy and rename it](#copy-and-rename-the-application)
**before the first setup**. Check the [prerequisites](#run-it) first.
Run commands from the repository root unless a step says otherwise.

## Run it

You need a Unix system, a C/C++ toolchain, PostgreSQL 14 or later with its server tools
(`initdb` and `pg_ctl`), and Erlang and Elixir from
[`.tool-versions`](../.tool-versions). [mise](https://mise.jdx.dev) and similar tools
can install those two. [Other versions](deployment.md#erlang-and-elixir) also work.
Use a non-root account. Leave `MIX_ENV` unset for the commands below.

`DEV_LOGIN_CODE` below sets a fixed sign-in code. Anyone who knows it can
sign in as any local user, including an admin, so use it only on a private
loopback server. For a [shared preview](podclave.md#members-only-preview),
omit the fixed code and use local mail. Run the account creation command
only once.

```sh
bin/setup
mix run --no-start scripts/create_user.exs admin@example.invalid --admin
DEV_LOGIN_CODE=123456 bin/dev
```

During setup you may see [a Cloak advisory](settings-and-secrets.md#the-cloak-advisory)
about AES-CTR. The vault uses only authenticated AES-GCM.

## Take a tour

1. Open [the sign-in page](http://127.0.0.1:4000/login) and enter that address.
2. Enter `123456` in the same browser. `DEV_LOGIN_CODE` sets this fixed code for local
   work. Without it, the app makes a real code and keeps the email in memory. To read
   the latest one, type `mail.()` in the terminal where `bin/dev` runs.
3. Open **My profile** in two tabs. Start a draft in one. Save a few changes
   to your name in the other. After a short pause the first tab shows a
   [change notice](profile-notices.md) and keeps your draft. The last
   save wins. Check your greeting and local time on the home page.
4. Open **Runtime settings**, edit `sweep_batch_size`, save a value of at least 5 and
   select **Show values** in the history. Then edit it again and **Restore default**.
5. Open **Users** and create an ordinary user. Select **Impersonate**, check
   the read-only profile, then select **Return to admin**.
6. Open **BinaryKV cleanup**. Add five sample keys, `sample:1` through `sample:5`.
   The page refreshes every two seconds. It reads the first key with `fetch/1`
   and counts rows across the whole table. After five seconds the lookup returns
   `:error` even if cleanup has not run. Select **Run sweep** to wake the Oban
   job. The expired row count falls as the worker frees space. The job can also
   run on its own.
7. Back on the home page, expand **Secrets and the vault**. These notes and the
   cleanup page are for admins in development and test only.
8. Open **Hot patches** to see the connected nodes. Every admin can replace
   running code, including in production. Read the [guide](hot-patches.md)
   before you select **Apply**. The tour needs no patch.

## Local examples

Use the IEx console that opens when you run `bin/dev` in a terminal.
Use sample data only. Keep secrets, sign-in codes, addresses and setting
values out of logs and agent output.

### BinaryKV

Run these lines together. The entry lasts 60 seconds. A second caller
cannot claim the same key while the entry is live.

```elixir
alias GoodBones.BinaryKV
:ok = BinaryKV.put("report:42", %{"counts" => [1, 2]}, ttl: 60)
{:ok, %{"counts" => [1, 2]}} = BinaryKV.fetch("report:42")
false = BinaryKV.put_new("report:42", "mine")
```

Once the key expires, a lookup returns `:error` and one caller can claim
it with `put_new/3`. Cleanup can happen later. Encoded values can be up
to 1 MiB. They are unencrypted. See the [storage limits](conventions.md#binarykv).

### Runtime settings

Declare the type, default and purpose of each setting in code. The cleanup
worker reads the batch size with `GoodBones.Knob.get(:sweep_batch_size)`.
Use **Runtime settings** to edit it. **Show values** reveals the previous
and new overrides. Follow the [Knob conventions](settings-and-secrets.md#knob)
when adding a setting or checking a revision.

### Secrets

Use a disposable example in the local console. Keep the reference in
your own table. Use the same purpose to read it.

```elixir
alias GoodBones.Secrets
ref = Secrets.create!("sample", "billing")
{:ok, "sample"} = Secrets.fetch(ref, "billing")
:ok = Secrets.delete(ref)
```

The last line deletes the sample. See [how to replace a secret](settings-and-secrets.md#secrets)
and [how to rotate the vault key](settings-and-secrets.md#vault-key-rotation).

### Rust in the same process

Rust is optional. The [standalone example](../examples/rustler/README.md)
compares a native function with its Elixir version. Return to a shell.
For the example, install Rust 1.91 or later and a C linker, then run this
from the repository root.

```sh
(cd examples/rustler && mix deps.get && mix test)
```

Use Rustler’s `DirtyCpu` scheduler for CPU work that can take more than
about a millisecond.

## Local development

| Command | Use it | What it does |
| --- | --- | --- |
| `bin/setup` | Once, or to repair a checkout | `bin/resume`, then builds the CSS and JavaScript |
| `bin/resume` | After a restart or a pull | Gets dependencies, starts Postgres, applies migrations and exits |
| `bin/dev` | To develop | `bin/resume`, then runs the server until you stop it |
| `bin/db start` or `stop` | When needed | Starts or stops only the Postgres of this checkout |

The scripts keep your data on repeat runs. Setup, resume and startup require development
mode. Before creating or migrating a database, `mix db.setup` checks the database name
and the socket in this checkout. Tests use a separate database in the same private
Postgres cluster. Postgres has no TCP listener. The first app start creates
`.local/vault.key`. Use `PORT=4100 bin/dev` if
port 4000 is busy. For an HTTPS preview or tunnel, set `DEV_ORIGIN` to its exact
origin, such as `https://preview.example.invalid`. Do not use
`DEV_LOGIN_CODE` with a preview that other people can open, because anyone who knows the
code can sign in as any local user. On Podclave, use [these scripts](podclave.md).

## Before you commit

```sh
mix format --check-formatted
mix compile --warnings-as-errors
mix test --warnings-as-errors
```

The [CI workflow](../.github/workflows/ci.yml) runs all three checks with `MIX_ENV=test`.

## Copy and rename the application

Record the Good Bones commit you started from. Copy the tracked files into
a fresh Git repository. Leave behind the old Git history, build products,
local database and vault key. Commit the files, then rename the application
before the first `bin/setup`. This example uses `MyApp`.

```sh
git grep -IlzE 'GoodBones|good[_-]bones' |
  xargs -0 perl -pi -e 's/GoodBones/MyApp/g; s/good_bones/my_app/g; s/good-bones/my-app/g'
for dir in lib test; do
  git mv $dir/good_bones $dir/my_app
  git mv $dir/good_bones_web $dir/my_app_web
done
git mv lib/good_bones_web.ex lib/my_app_web.ex
bin/setup && mix format && mix test
```

Replace the [project README](../README.md) and artwork with your own, remove
what you do not need and [choose a mail provider](accounts.md#mail).
[0BSD](../LICENSE) lets you reuse Podclave LLC’s code, documentation and
artwork without retaining its notice. Keep the [third-party notices](../THIRD_PARTY_NOTICES.md)
that apply to the material you distribute, including the Phoenix MIT notice
for the adapted templates.

## Revisit the reference

Your copy will grow in its own direction. When it’s time to revisit a
decision, give an agent the commit you started from, the current Good Bones
reference and your application. Try a question like this one.

> How has the recurring worker changed since this project started? Which
> failure does each change address? Show the test that would expose
> the same problem in this application.

Keep the changes that earn their place in your product.
