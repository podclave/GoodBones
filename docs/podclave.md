# Podclave setup

A World admin can put these scripts in the repository settings. They run in the
directory of the repository. Nothing else in this repository depends on Podclave.

Setup script:

```bash
set -euo pipefail
if ! ls /usr/lib/postgresql/*/bin/initdb >/dev/null 2>&1 ||
   ! command -v cc >/dev/null || ! command -v c++ >/dev/null || ! command -v make >/dev/null; then
  sudo apt-get update
  sudo apt-get install -y postgresql build-essential
fi
mise install
mise exec -- bin/setup
# A World update saves the disk, so stop the database first.
if [ "${PODCLAVE_WORKSPACE_KIND:-}" = refresh ]; then bin/db stop; fi
```

Resume script:

```bash
set -euo pipefail
mise exec -- bin/resume
```

## Members-only preview

Use a fresh checkout with local data only. Leave `MIX_ENV` and `DEV_LOGIN_CODE`
unset. A fixed code would let other members sign in as any local user.

1. If the scripts above have not run, run the setup script. Create a local admin
   once with the [account creation command](getting-started.md#run-it).
2. Start `mise exec -- bin/dev` in a terminal. Expose port 4000 as a members-only
   Public URL. Copy the exact HTTPS origin without a path or trailing slash.
3. Stop the app and restart it with that origin. Replace the example below.

   ```sh
   DEV_ORIGIN=https://preview.example.invalid mise exec -- bin/dev
   ```

4. Open `/login` at the protected URL. Request a code and read the latest message
   privately with `mail.()` in the server terminal. Open **My profile** and save a
   change to check the LiveView connection.

After a park, start the app with the same origin and expose the port again. A
restart ends local browser sessions. The database and vault key stay in `.local/`
until the Workspace is removed.
