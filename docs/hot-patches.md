# Hot patches

Use **Hot patches** to add or replace running code during an incident. A patch
avoids the reconnects and interrupted jobs that a restart can cause. Put the
permanent fix in the source and ship it in a release. For an adjustable value, use a
[runtime setting](settings-and-secrets.md#knob).

**In the starter, every admin can apply a hot patch.** Treat that as permission
to run code in production. You can restrict it or remove the feature.
`GoodBones.HotPatch.apply/2` makes the access decision. The page uses the existing admin
session. The server checks it again on Apply and refuses impersonation. Even
compilation can run code with the app's privileges. A separate compiler keeps
candidate modules out of the running app during validation. It is not a sandbox.

## Apply a patch

1. Review and test the source first. Keep public functions and data formats
   compatible. Changes must work while nodes run different versions.
2. Open **Hot patches** at `/admin/hot-patches`. Check the connected nodes
   against the nodes you expect. An absent node will miss the change.
3. Paste one or more complete module definitions, up to 64 KiB in total. You
   can define a new temporary helper and replace its callers in the same paste.
   Keep the public functions of release modules. Use a fresh name for a new
   module. The tool cannot replace itself or a dependency.
4. Select **Apply** once. This starts the change immediately. It targets this
   node and the peers connected at submission. Check the row for each module
   and node before you leave the page.

## What can compile

The compiler accepts normal Elixir definitions, including macros, controller
plugs, component attributes and slots. For example, you can paste the files
for `SessionController`, `CoreComponents`, `KnobLive` or the `Accounts.Event`
schema unchanged. Replacing a macro does not rebuild its callers.

Use a release for these changes.

- **Build settings and running state.** The compiler has the code files in
  a separate VM. It does not have the original Mix project, application
  configuration or running processes. A computed attribute such as
  `@lookup Map.new([one: 1])` works. A module-level `Mix.env()` branch or
  `Application.compile_env` read is refused, even with a default. At module
  scope the check rejects direct function calls to `Mix`, `Application`,
  `System`, `Process`, `:application`, `:os`, `:ets` and `:persistent_term`,
  as well as `self` and `send`. An ordinary function can read settings when
  it runs on the application node. Check helpers and macros yourself. The
  compiler cannot detect every indirect dependency on state.
- **Additional modules.** Paste only complete top-level module definitions.
  Leave out standalone expressions, nested modules and load hooks. The output
  must match the named modules exactly. For example, a schema with redacted
  fields can generate an extra `Inspect` implementation. An embedded schema
  can also define another module.

The app compiles the paste once. A compile error, warning or unexpected module
stops the operation before distribution. Each node must answer and have a
matching build. The check compares application code on disk, the Elixir version
and the OTP major version. Check that dependencies and configuration match too.

## Read the results

If a preliminary check fails, no node loads the set. **Skipped** means another
check blocked the change. **Incomplete build** can occur after removing a module
during development. Rebuild and restart that node.

Each node checks its state again and loads the changed modules together. The
app then reads back the running code. **Release** means the original code.
**Patched** identifies a replacement. **Temporary** identifies a loaded module
with no release file. Both show a short fingerprint. **Absent** means the
module is missing on that node. If a name is already in use outside the
application, the check blocks the set.

- **Verified** means the loaded module matches the submitted build on that
  node. Check the behavior of open pages and running jobs separately.
- **Old code in use** means a process is still executing a previous version
  or may return to it. The tool uses soft purge and skips the swap if the
  old code is busy. Wait for those calls to finish.
- **Changed** or **Load failed** means you must check that node. Other nodes
  may already run the patch.
- **Unknown** means the app could not confirm the outcome. A timed-out load
  can finish later. Check the node before trying again.

## Open pages and stored functions

Soft purge cannot see every function kept in process state. An anonymous
function or local capture can keep using its original code after one patch
and raise `BadFunctionError` after a later purge. A live page can crash and
lose its draft. Use a remote capture such as `&UserAuth.check_user/3` for a
long-lived callback. It calls the current version on each event.

Changing the hook registration only affects new mounts. If a page already
holds an older anonymous hook, have the user save their work and reconnect
with a fresh page before relying on the new check.

The log records the actor, source digest and results by module and node. The
tool does not save the source or compiled patch. It has no restore action or
automatic replay. New and restarted nodes run the code in their release.
Temporary modules disappear on restart. Include their definitions again if
a later patch needs them at compile time.
Replacing code does not migrate running process state. Restarting or deploying
does not undo writes or other effects of code that already ran.
