# Debounce a job for one profile

A burst of profile edits should produce one useful notice. Each save moves the
deadline of the pending job. To see it, open **My profile** in two tabs. Type a
draft in one and save several changes in the other. After three quiet seconds
and the next queue pickup, the first tab warns you. Your draft stays in the
form. The last save still wins.

## How it works

1. [Profiles.update_profile/2](../lib/good_bones/profiles.ex) saves the profile
   and schedules the notice in one transaction. If scheduling fails, the save
   rolls back. The unique owner index settles concurrent first saves. Each write
   holds the profile row lock until commit. An unchanged profile needs no job.
2. [NotifyChange](../lib/good_bones/profiles/notify_change.ex) moves the deadline
   of the one unclaimed job for this profile. It uses one conditional update.
   If Oban claims the job first, Postgres rechecks the condition after the wait.
   The update matches no row, so the save inserts a follow-up. Further writes
   can move that follow-up even while the first run is still busy.
3. The job carries only the profile ID. The worker reads the current owner and
   update time together. It skips a deleted profile or a profile with a newer
   notice waiting. An early pickup sleeps again. A failed run can retry without
   changing the follow-up.
4. PubSub sends the update time to the owner's topic. The page checks the saved
   profile before it warns the user. Repeated or late notices cannot replace a
   draft. An impersonating admin stays read-only.

## Limits

Use the context for every write. This relies on the profile lock, Postgres
Read Committed and the Oban OSS claim setting `attempted_at`. A direct job
insert bypasses the lock. Check these rules when you upgrade Oban.

The delay starts at scheduling time. Keep node clocks in sync. Continuous
writes can keep moving the deadline. A retry or a rescued job can overlap
another run or send a second notice. There are three attempts per job.
PubSub can miss a disconnected tab. Reloading reads the saved profile.
Use this pattern for work that can safely run again.

The [race tests](../test/good_bones/profiles_concurrency_test.exs) use separate
connections and real commits. They pause a worker after its read and force
database errors on both the save and the worker.
