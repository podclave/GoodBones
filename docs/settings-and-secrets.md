# Settings and secrets

There are three kinds of configuration:

- **Boot inputs** come from the environment: database access, `SECRET_KEY_BASE` and
  the path of the vault key.
- **Secrets tied to a record**, such as a customer's API token, go into `GoodBones.Secrets`.
- **Runtime settings** go into `GoodBones.Knob`. An admin can change them.

## Knob

Declare each key, its type, default and help text in `lib/good_bones/knob.ex`. A type
is an integer range, a boolean or a map of text to text. The cleanup worker reads
`sweep_batch_size` and `sweep_seconds`. The editor also has a sample map, `job_labels`.
No current setting needs a boolean. The [sign-in policy](accounts.md#self-registration)
is compiled into the app. `Knob.get/1` reads local memory and raises for an unknown key.

An admin uses the editor at `/admin/knobs`. Code uses `Knob.set/3` and `Knob.clear/2`
with `actor: current_user` from the session, and `expected: revision` to refuse a
stale edit. The editor always supplies the revision. Omitting it in code allows an
unconditional edit by an admin. Each write owns its transaction, checks the session
and admin role, and records the key, actor, action and time.

Each override has an encrypted row in `secrets`, and key rotation includes it. A clear
records a return to the default. Defaults live in code, so history shows "default"
without a copy of the default at the time. The history lists changes without values.
**Show values** reveals the overrides before and after a change, and
`Knob.reveal(id, actor: current_user)` does the same in code. Both need a live admin
session. Do not log the result. Knob does not delete old values. To remove one, give its
`secret_id` from `knob_events` to `Secrets.delete/1`. The history then shows "not
available". Do not remove the value of the newest change of a key.

After a commit, a PubSub message with the key and revision tells each node to read the
new value. Each node also checks once a minute, in case it missed a message. If the
database does not answer, the node keeps its old value and tries again a minute later. So
a change usually arrives at once, but there is no fixed limit. For the short time in which
the cache process restarts, a node uses the declared defaults, so choose safe ones.
Do not use a Knob for a rule that must change on all nodes at once.

If a stored value is not valid, for example after you change a type, the node keeps its
last valid value, or the default after a restart. The editor marks it.

Use Knob for application-wide settings, including sensitive configuration that
admins manage on purpose. Every admin can reveal current and past overrides.
Never put a sensitive value in a default, because defaults live in source code.
Use [Secrets](#secrets) for a secret tied to one record, such as a customer's API token.

In a test, use `Knob.with_override(:sweep_seconds, 5, fn -> ... end)`. It applies to
the test process and its tasks, and does not write to Postgres.

## Secrets

`Secrets.create!(bytes, purpose)` returns a UUID. Store it in your own table as a
foreign key to `secrets`. `Secrets.fetch(ref, purpose)` returns `{:ok, bytes}` or
`{:error, :unavailable}`. The encrypted value contains its own ID and purpose, so a copy in another row, or a read
with another purpose, does not open.

To replace a secret, create the new one, change your reference and call
`Secrets.delete/1` for the old one, all in one transaction. Never put secret values in
logs, job arguments or PubSub messages.

### The Cloak advisory

`mix deps.get` warns about Cloak 1.1.4:
[EEF-CVE-2026-95105](https://osv.dev/vulnerability/EEF-CVE-2026-95105), high severity. The
warning is valid for the package. Two modules that Cloak supplies, `Cloak.Ciphers.AES.CTR`
and `Cloak.Ciphers.Deprecated.AES.CTR`, decrypt without authentication. Someone who can
write to the stored ciphertext, and knows or guesses the plaintext, can change it to a
value of their choice.

The advisory gives this workaround: configure `Cloak.Ciphers.AES.GCM`, re-encrypt old
values, and remove both CTR modules from the vault. GoodBones started in that state:

- The vault configures only AES-GCM, for the write key and for the read key of a rotation.
  AES-GCM authenticates each value and rejects a changed one.
- The vault does not decrypt CTR ciphertext, even if it was made with the same key and has
  the tag of that key. Tests check this and the configured ciphers.

The affected modules are still in the package, and no fixed version existed on 26 December
2026. See the [upstream issue](https://github.com/danielberkompas/cloak/issues/132). So
keep the warning visible, never add a CTR cipher to the vault, and update Cloak when a
fixed version exists.

## The vault key

The key is a file with exactly 32 random bytes, the same on all nodes that share a
database. Production reads the path from `VAULT_KEY_FILE` and never creates the file.
Development creates `.local/vault.key` on the first start. A copy of `.local/` thus
contains both the key and the data.

Each start checks the key against the database before the app serves requests:

| The node stops with | Do this |
| --- | --- |
| `:vault_key_file_missing_or_invalid` | Check the path, the permissions and the size of 32 bytes. |
| `:vault_read_key_file_missing_or_invalid` | The same, for the second key. It must differ from the first. |
| `:vault_key_does_not_match_database` | Restore the matching key from your separate backup. During a rotation, check that all nodes have the same two keys. |

Do not delete `vault_checks` rows or make a new key to get past a failure. The secrets
would stay unreadable.

## Vault key rotation

One key writes. During a rotation, each node can also read one other key. Cloak
encrypts with the first configured cipher and uses the tag on each value to
select the key that decrypts it. `vault_checks` holds one check row for each key,
and its state is `staged`, `active` or `retired`. A node starts only if its keys
agree with these rows.

Only an operator starts a rotation. In the steps, A is the current key and B is a
new file of 32 random bytes. Put both files on every node. Deploy each step to
**all** nodes before the next one. The database cannot see a node that you missed.

1. **Stage.** Keep A as `:bootstrap` and add B as `:read_key`. The first node
   that starts records B. A node with a different second key does not start.
   In a release, these are `VAULT_KEY_FILE` and `VAULT_READ_KEY_FILE`.
2. **Check.** On every node, `GoodBones.Vault.key_ids()` must show the same
   `write` and `read` identifiers. These are not secret.
3. **Flip.** Exchange the two paths and restart the nodes one at a time. Nodes
   on both sides can read all values. From this point, a node with only one of
   the keys does not start. To go back, exchange the paths again.
4. **Re-encrypt.** On one node, repeat `GoodBones.Vault.Rotation.reencrypt(100)`
   until it returns `{:ok, 0}`. Each call is one transaction of at most 100
   secrets. If it stops, run it again. IDs, purposes and values do not change,
   and Knob writes can continue.
5. **Retire.** Call `GoodBones.Vault.Rotation.retire(old_id)` with the
   identifier of A. It waits for open writes, then authenticates every secret
   with B before it retires A. This is one transaction that reads all secrets,
   and a node that starts at that time waits for it. With many secrets, measure it in
   staging first, and do not deploy while it runs. If it returns `{:error, {:remaining, n}}`, a node
   still writes with A, or a write was open. Fix that and repeat step 4.
6. **Remove.** Remove `:read_key` from the configuration and restart the nodes.

Postgres accepts a new or changed secret only under a registered, active key.
After step 5, it refuses A, also from a node that you missed. `GoodBones.Vault.Rotation.status()`
shows the states and the number of secrets left.
To cancel after step 1, run steps 4 and 5 on a node that writes with A, with the
identifier of B. A retired key cannot be used again.

- `{:error, {:unreadable, id}}` means that a secret is damaged. Nothing changes.
  Repair or remove that row, then continue.
- Rotation does not change old backups. Keep A in separate storage for as long
  as you keep a backup from before step 5. If A leaked, also replace the secrets
  themselves at their providers.
- Rotation covers the `secrets` table. If you encrypt other columns directly
  with `GoodBones.Vault`, move them yourself before step 5.
- A full database restore needs no extra step. For a data-only `pg_restore`, use
  `--disable-triggers`.
