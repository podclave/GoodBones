# ![GoodBones in white beside a steel frame with an orange column on a concrete foundation.](docs/images/goodbones-hero.webp)

[Why Good Bones](#why-good-bones) · [What’s included](#what-is-included-and-why) · [Reference](#reference)

## Why "Good Bones"

When the demo becomes the product, will your team still want the architecture?

AI changes the calculus of choosing a language and stack. Some are saying it doesn't matter any more, even more are *hoping* it doesn't matter any more. But it now matters more than it ever has before. And as AI advances this only gets more important, not less.

AI makes building software astonishingly fast. It also makes it easy to accumulate a stack of clever shortcuts before anyone has reason to question them. The prototype works, customers arrive, and the decisions that bought you speed in the first week start slowing down every change. You can’t see bad bones from the outside. A polished product can have them just as easily as a rough prototype.

That’s why Elixir and Phoenix make such a strong case. Live interaction, concurrency, background work and data access fit together on a battle-tested runtime. One architecture from a blank page to a substantial, production-ready product. You keep the same foundation from prototype to production. Fewer moving parts, fewer places to look when something goes wrong, more room to build.

GoodBones is a Phoenix application you can copy, and includes patterns that come from building and running real applications at scale. This repository brings them together the way a new application ought to start today. Make it yours. Come back with your agents when you want to reconsider a decision.

## What is included, and why

### Elixir and Phoenix

Phoenix comes with the batteries included. You appreciate that most when
a simple feature grows. Yesterday a form had to save a change. Today it
also needs to tell someone editing in another tab. Phoenix PubSub carries
the news. LiveView can show it without disturbing the draft. The
[two-tab tour](docs/getting-started.md#take-a-tour) shows how little stands
between the [page](lib/good_bones_web/live/profile_live.ex) and the
[Elixir code that saves the profile](lib/good_bones/profiles.ex).

The Erlang runtime gives each connected page a lightweight process. Many
pages and job workers can run concurrently. A failed request usually affects
that request alone, and supervisors restart long-lived processes such as
the settings cache. You get that isolation inside one application. The web
layer uses [ordinary Phoenix conventions](docs/conventions.md#web-pages)
and one plain CSS file.

### Rust where it counts

“Oh, but it’s not the absolute fastest language possible!” Problem solved.
When you need Rust it’s easy to integrate and call almost transparently
from your application. Use it where and when you need it, and the 99% of
the application that doesn’t need it will thank you.

We include docs for your agent so it can set up
[Rustler](https://hexdocs.pm/rustler) and the toolchain to make this very
simple. The [standalone example](examples/rustler/README.md) counts the
bits that differ between two equal-length binaries. Its tests compare the
result with the Elixir version. GoodBones itself needs no Rust toolchain.

### Postgres

A relational database belongs at the foundation of a product. Give Postgres
the rules that must hold even when two servers act at once. Two tabs can
both save a person’s first profile. A unique index on the owner keeps one
row. Both saves get the same profile ID. The profile change and the job
that announces it commit in one transaction. If scheduling fails, the
change rolls back.

Who can do this, and what happens next? For many applications, scattering
the answer across database policies, obscure and complex database
functions, browser code, and separate services makes every change harder
to follow and reason about, even for LLMs. Keep those decisions in Elixir,
beside the feature and its tests. Give Postgres the job of protecting the
integrity of the data rather than also becoming an auth layer. You have
one application to understand and one database to back up and monitor.

### Background jobs

Put the queue in the same database as the work that calls for it.
GoodBones uses the standard open-source [Oban](https://hexdocs.pm/oban)
engine. A burst of profile edits should produce one useful
[notice](docs/profile-notices.md). Each change moves the deadline of the
pending job. After three quiet seconds the job is due. If a worker has
already claimed it, the next change schedules a follow-up. A worker can
finish its work and crash before it reports success. [Make the work idempotent](docs/conventions.md#background-jobs).
A second notice, for example, leaves the draft alone.

Admins can inspect jobs and queues in the [read-only Oban dashboard](docs/conventions.md#background-jobs)
at `/admin/oban`.

At startup, GoodBones makes sure the [BinaryKV cleanup job](lib/good_bones/sweep_expired_keys.ex)
exists. The worker deletes one batch of expired keys, then snoozes the same
job until the next pass. A check every minute replaces a missing job. A
Postgres lock lets only one pass delete rows at a time. All of this runs on
open-source Oban. **For a substantial application, buy [Oban Pro](https://oban.pro).**
Cluster-wide limits, workflows and batches are hard to build and harder to
maintain. The license is well worth the price.

### BinaryKV

A cached report, a marker and a short-lived claim rarely justify running
another service. [BinaryKV](docs/getting-started.md#binarykv) gives them one
Postgres table, text keys and optional expiry times. It stores supported
Erlang terms directly. A map comes back as a map, with its lists, tuples
and numbers intact.

Expiry and cleanup are separate decisions. The moment a key expires,
another caller can claim it. The cleanup job can free the space later.
Values are unencrypted. Keep secrets in the vault. Give searchable data
a table of its own. If you need to join on a value, it belongs in a
column. See the [storage limits](docs/conventions.md#binarykv).

### Runtime settings with Knob

When the database is struggling, you want to reduce a batch size without
waiting for a deploy. Knob gives each setting a type, a default and a purpose
in code. Admins can change a value at runtime, see who changed it and when,
and restore the default. A revision check keeps an older tab from overwriting
a newer edit.

Each node [reads settings](docs/getting-started.md#runtime-settings) from fast local memory.
Postgres holds the encrypted overrides, including their history. After a
commit, PubSub broadcasts the key and revision. Each node reads the change
and also checks once a minute for updates it missed.
Use [Knob](docs/settings-and-secrets.md#knob) for application-wide
settings, including sensitive configuration
that is intentionally managed by admins. Admins can reveal current and
historical values; use the separate vault for secrets tied to individual records.

### Secrets and Cloak

How many tables would you have to touch to rotate an encryption key?
GoodBones keeps secrets in one place. [Cloak](https://hexdocs.pm/cloak)
encrypts each value with AES-GCM. Other tables hold a reference. Each
encrypted value includes its own ID and purpose. The vault refuses to
open a copy in another row or return it for a different purpose.

Keep the vault key outside Postgres and back it up separately. The app
checks it at startup and refuses to serve requests with the wrong key.
During [key rotation](docs/settings-and-secrets.md#vault-key-rotation),
nodes can read with two keys while each writes with one. Once a key is
retired, Postgres refuses a write under that key even from a node that
missed the change. See [how to replace a secret](docs/settings-and-secrets.md#secrets).

### Sign-in and sessions

Email sign-in makes a deliberate trade. You can leave password storage and
resets out of the application. Control of the mailbox gives access to the
account. A six-digit code works once, in the requesting browser, within
ten minutes. Requests and guesses are limited. Known and unknown addresses
get the same browser response. A request and its mail job commit together,
and the worker makes one delivery attempt.

What happens when someone loses access with a page still open? Sessions
live in Postgres. An admin can end a session immediately. LiveView checks
the session before every event, including the next save. By default only
existing enabled accounts can sign in. Opening
[self-registration](docs/accounts.md#self-registration) is a decision
you make in code. GoodBones does not include a second factor or single sign-on.

### Impersonation

The fastest way to understand a support request is often to see the page
as the user sees it. Under **Users**, an admin can find, create and disable
accounts, end sessions and see active impersonations. An admin can act as
an ordinary user without asking for a sign-in code. Both identities stay
visible, and admin access is suspended until the admin returns.

Decide what support can do in each feature. **My profile** allows a look
and refuses a save. GoodBones records the start, return and revocation of
an impersonation. An [audit of what happens in between](docs/accounts.md#impersonation)
belongs with the feature and needs both identities.

### Hot patches

A release is the normal way to ship a fix. During an incident, restarting
nodes can add a surge of reconnecting pages and interrupted jobs just when
the system has the least room for them. Erlang can load a change in memory
on a running node. Existing processes keep their state. A single patch
can add a temporary module and replace existing application modules together.

If application nodes restart, the deployed release code is active again. Use
a release for changes that need build settings or generate extra modules.
Read the [incident guide](docs/hot-patches.md) before you need it.

Every admin has hot-patch authority in the starter, and you can customize
that or remove the functionality entirely, depending on your preferences.

### Runtime, tests and deployment

A test for two simultaneous writes needs two database connections. A
single shared transaction can hide the very race you set out to find.
The [profile tests](test/good_bones/profiles_concurrency_test.exs) use
separate connections and real commits. Erlang and Elixir are pinned, and
each checkout has a private Postgres cluster with separate development
and test databases.

GoodBones builds a release and a container image. The [deployment guide](docs/deployment.md)
covers migrations, clustering, trusted proxies and health checks. The
distinction between `/livez` and `/readyz` matters. A database outage should
take a node out of traffic. Restarting the web server won’t repair the
database. Choose your host and [mail provider](docs/accounts.md#mail),
then set up metrics, alerts and backups for the service you run.

## Reference

- [Run it](docs/getting-started.md#run-it) (local setup) · [Take a tour](docs/getting-started.md#take-a-tour) · [Local examples](docs/getting-started.md#local-examples)
- [Copy and rename the application](docs/getting-started.md#copy-and-rename-the-application) · [Revisit the reference](docs/getting-started.md#revisit-the-reference)
- [Local development](docs/getting-started.md#local-development) · [Before you commit](docs/getting-started.md#before-you-commit)
- [Conventions for web pages, forms, data and jobs](docs/conventions.md)
- [Profile notices and debounced jobs](docs/profile-notices.md)
- [Sign-in, user management, impersonation and mail](docs/accounts.md)
- [Runtime settings, secrets and vault key rotation](docs/settings-and-secrets.md)
- [Deployment](docs/deployment.md) and [hot patches](docs/hot-patches.md)
- [Podclave setup](docs/podclave.md) and [instructions for agents](AGENTS.md)
- [License](LICENSE) · [0BSD](https://opensource.org/license/0bsd) · Copyright (c) 2026 Podclave LLC.
  You can use Podclave LLC’s code, documentation and artwork without retaining
  its notice. [Third-party materials](THIRD_PARTY_NOTICES.md) keep their own licenses.
