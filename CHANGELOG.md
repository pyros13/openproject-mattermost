# Changelog

## 1.3.4 — 2026-12-09

- Project → Mattermost has “Post new tasks and updates to the project channel”. When it is checked, the project channel gets the new task card and later updates, including when Inform is private DMs. Private DMs are unchanged. Inform set to private DMs does not post to the channel unless this is checked.

## 1.3.3 — 2026-12-07

- The task creator receives the Mattermost card, including when they created the task. The owner is treated as a watcher, which is OpenProject's default, so later changes reach them too. A comment is still not copied back to the person who wrote it.

## 1.3.2 — 2026-12-07

- A comment is still not copied back to the person who wrote it, but their Mattermost card is updated when they change status or other fields.
- Files posted in a Mattermost thread are saved on the work package. The other threads get the file. It is not posted again into the thread it came from.

## 1.3.1 — 2026-12-07

- Administration → Mattermost shows the loaded plugin version and has a Check plugin version button. It compares the running process with `version.rb` on disk. Administration → Plugins stays on the old number until the web and worker processes are restarted.

## 1.3.0 — 2026-12-07

- The bot reads replies on the threads it created and adds them as work package comments. No Mattermost webhook is required. A comment from one private thread is copied to the other people's threads, not back to the person who wrote it. A reply in the project channel is not posted again into that same channel.
- Direct messages follow each person's OpenProject notification settings. Assignee, accountable, watcher, shared, and mention still apply. Comments, creates, status, priority, and dates are sent only when that person enabled them. The author of the change is not notified.

## 1.2.9 — 2026-09-25

- List, user, version, and hierarchy custom fields show their names in the card and the thread. A list value is the option label, not the option id. Numbers, dates, text, and yes/no stay as themselves.

## 1.2.8 — 2026-09-25

- Thread lines use the custom field name (PW Start Time), not “Custom fields 7”.
- Description changes show the text, not “Description updated”.
- The main card is rewritten when a selected field changes, including custom fields and description, so it shows the new values.

## 1.2.7 — 2026-09-25

- Administration → Mattermost can choose which attributes are posted, per workflow (work package type). Uncheck “Use the default fields” on a type to give that workflow its own card and thread fields, including that type’s custom fields.

## 1.2.6 — 2026-09-23

- Enabling the Mattermost module, creating a project, or copying a project turns **enabled** on (it was left off).
- `PATCH /api/v3/mattermost/projects/:id/settings` accepts `{ "enabled": true }` as well as `notify_mode`. Either field is enough.

## 1.2.5 — 2026-09-23

- Default Inform is **users** (column, model, and blank values).
- Creating a project inserts a Mattermost settings row with `notify_mode: "users"` before the first task notification.
- APIv3 `PATCH /api/v3/mattermost/projects/:id/settings` with `{ "notify_mode": "users" | "group" | "both" }`. `:id` is the project id or identifier. `GET` returns the current mode.

## 1.2.4 — 2026-08-31

- DMs also go to **all project members** and anyone the work package is **shared with** (plus the existing author / assignee / accountable / watchers / groups). Unknown Mattermost users are still skipped.

## 1.2.3 — 2026-08-31

- DMs go to **every person on the work package**, not only the creator or the person who just edited: author, assignee, accountable, watchers, members of those groups, everyone who already got a DM, and the updater.

## 1.2.2 — 2026-08-31

- Unknown Mattermost users are **logged and skipped**. Everyone else still gets the channel post and DMs. A missing `admin` no longer aborts the whole send.

## 1.2.1 — 2026-08-31

- Test DM looks up Mattermost by OpenProject **login then email**, and says who it resolved. A dedicated **Send a test DM to me** button always DMs you (even if Inform is still channel-only).
- Channel-only Inform never sent DMs on Test. Save Inform as DMs or both.

## 1.2.0 — 2026-08-31

- Per-project **Inform**: project channel, private DMs to task members, or both.
- DMs use each member's OpenProject username as the Mattermost username (assignee, accountable, author, watchers). Same status card + thread as the channel.

## 1.1.6 — 2026-08-24

- Status card follows the **live work package**, not only journal diffs. "On Hold" (and other statuses that OpenProject folds into an existing journal) was skipped as `no new payload` and Mattermost kept the old status.

## 1.1.5 — 2026-08-24

- Card accent uses the work package **status color** from OpenProject (Administration → Work packages → Status).
- Thread replies start with the OpenProject user who commented or changed the work package.
- Files post once: `attachments_N` is a file, not a field diff, and the extra `ATTACHMENT_CREATED` post is skipped.

## 1.1.4 — 2026-08-24

- Comments and status changes inside OpenProject's journal aggregation window were skipped (`journal N already processed`). The create journal is reused, so we now post the **delta** (new comment text, new status names) instead of ignoring the same id.

## 1.1.3 — 2026-08-24

- Allow deleting work packages: `mattermost_work_package_posts` (and project settings) now cascade on delete. Bulk delete was hitting `PG::ForeignKeyViolation`.

## 1.1.2 — 2026-08-24

- Fix SyntaxError in `Formatter.plain_text` (broken quote after HTML entity decode). Comments now use `CGI.unescapeHTML`.

## 1.1.1 — 2026-08-24

- Human-readable thread replies: **Opened by Name**, **Status** New → In progress, comments as the comment text.
- Drop noise fields (`project`, `author`, `ignore_non_working_days`, derived dates, …) and raw ids. Status/type/assignee/priority resolve to names.
- Strip HTML (`<br>`, tags) from comments.
- Deduplicate the same journal (create event + aggregated event) via `last_journal_id`.

## 1.1.0 — 2026-08-24

- Actually post: work-package journals are handled on the same worker event outgoing webhooks use (`aggregated_work_package_journal_ready`), not a second silent job hop.
- Every skip is logged with `[mattermost]` (disabled, blank channel, missing bot token, not a work package). Look in web and worker journals.
- Check bot token (Administration) and Send a test post (project Mattermost) so a dead token or wrong channel id is visible immediately.
- Empty token on save no longer wipes the stored token.
- Reads plugin settings from both hyphen and underscore keys.

## 1.0.2 — 2026-08-24

- Boot fix for OpenProject 17 / Rails 8.1: drop `include Admin::Settings::SettingsHelper` (that constant is not in core). Admin settings now match the GitHub integration controller (`layout "admin"`, `menu_item`, `require_admin`).
- Plugin settings partial path is `settings/mattermost` so Administration → Plugins → Configure renders.
- HOTFIX.md: restarting git SHA `bb7f2c81ad20` is not an update — delete the include in the vendor copy to boot, then rebundle 1.0.2.

## 1.0.1 — 2026-08-24

- Drop the 2013 `openproject-plugins` gemspec dependency. It pinned `rails ~> 3.2.9` and Bundler refused the plugin on OpenProject (Rails 8.1). Plugin APIs (`OpenProject::Plugins::ActsAsOpEngine`) come from OpenProject core. No Rails dependency either.

## 1.0.0 — 2026-08-24

- Post each work package as a single Mattermost status card via a bot account.
- Status, dates, assignee, type, priority and % complete rewrite the same post (`PUT /posts/{id}`) so `update_at` changes and the card UPs.
- Optional pin after bump.
- Comments, files, description, watchers, versions and other journal changes are posted as thread replies (`root_id`).
- Attachments are uploaded with the bot token and attached to the thread post.
- **One bot, many channels:** global server URL + bot token; **channel ID is per OpenProject project**.
- Per-project routing flags; channel id required when the project module is enabled.
