# ChatGPT project resumable batch export

This layer keeps the existing single-chat scripts intact. It uses the project inventory stored in the sibling `export-chats-data` repository, conservatively reconciles existing Markdown exports to conversation IDs, and prepares a browser-console runner for only the remaining conversations.

ChatGPT's page Content-Security-Policy blocks page JavaScript from connecting to `127.0.0.1`, so the batch runner deliberately does **not** use a localhost HTTP bridge. Instead, each successful conversation fetch creates one `AFCHAT_*.json` download package containing the raw conversation plus rendered Markdown. A local Ruby watcher ingests those completed downloads into `export-chats-data` atomically.

New captures are written as:

- `versions/<full-id>/<content-digest>/raw.json` — authoritative source response;
- `versions/<full-id>/<content-digest>/conversation.md` — derived active-branch Markdown;
- checked version metadata, immutable observations and a derived current index.

Earlier raw and Markdown files stay byte-for-byte unchanged at their original paths.

Runtime/checkpoint files live under `export-chats-tooling/.state/` and are ignored by Git.

## 0. Inventory your project

Open the ChatGPT Project you want to archive, copy `project_inventory.js`, and
paste it into that page's developer console. On macOS, from this checkout:

```bash
pbcopy < project_inventory.js
```

The script uses the project ID from the open URL and selected account ID from
the authenticated browser session. Empty and large projects are supported.
The first run exhausts cursors from "0". Listing stays sequential, with one
second between requests, no retries, and a 10,000-page hard limit. Non-OK
responses, including HTTP 429, stop without a new result; wait before retrying.

Successful downloads keep the existing YYYY-MM-DD - ChatGPT <project-id>
Project Inventory.json/.csv names. Long IDs are shortened only in filenames.
Retain previous JSONs under distinct names before saving new results; same-day
download names alone do not distinguish runs. JSON is the checkpoint and
reconciliation input. CSV remains an inspection export, including cumulative
rows and timestamp/observation status; it has no trusted checkpoint metadata.

### Daily discovery and explicit audits

After saving the first JSON, run reconciliation (section 1). It generates
.state/project_inventory_console.js, embedding that exact saved checkpoint.
Copy this generated script for the next daily run and paste it into the same
project's console:

~~~bash
pbcopy < .state/project_inventory_console.js
~~~

After success, save the new JSON and rerun reconciliation to regenerate the
next script. On an uninterrupted browser page, rerunning the bare source also
uses the last successful window.__chatProjectInventoryPrevious. Output remains
available as window.__chatProjectInventory and the compatibility alias
window.__adventureFinderProjectInventory.

Force an exhaustive audit before running either script:

~~~javascript
window.__chatProjectInventoryFullAudit = true;
~~~

Clear the persistent option afterward:

~~~javascript
delete window.__chatProjectInventoryFullAudit;
~~~

An audit is automatic when the latest successful full audit is at least seven
days old. Seven days is also the maximum baseline age allowed for a partial
result. Initial/missing checkpoints and baselines with unusable update times or
observed ordering anomalies use exhaustive pagination.

Malformed, corrupt, unsupported, project/account-mismatched or future-dated
checkpoints are refused before listing, never silently reset. Restore the last
valid matching JSON, regenerate the console script and force an audit. A failed
run does not replace the prior checkpoint or trigger downloads.

An optional count assertion also forces a full audit:

~~~javascript
window.__chatProjectInventoryExpectedCount = 500; // actual expected listing
~~~

Only non-negative safe integers, including zero, are accepted. The assertion
compares freshly observed IDs after exhaustion, never the cumulative total.
A mismatch refuses publication. Clear the persistent setting for daily use:

~~~javascript
delete window.__chatProjectInventoryExpectedCount;
~~~

A matched count does not prove server completeness or archived content.

### Inventory contract for downstream consumers (ECT-02)

This section defines the binding v0.2 inventory/timestamp contract. Legacy v0.1
JSON remains readable for historical reconciliation. ECT-02 consumes this contract
for update selection and versioned capture below; it does not change pagination.

- **schema** is adventurefinder-chat-project-inventory/v0.2; **producer** is
  project_inventory.js/ECT-01. **project_id** and non-secret **account_id** bind
  all records and baseline lineage to the browser selection. Tokens, session
  objects and credentials are never stored in manifests or logs.
- **conversations** is the cumulative known-ID set, including records absent
  from the current listing. Fresh observations replace metadata for that ID;
  absence never deletes an ID or establishes deletion/movement.
  **known_conversation_count** counts this set.
- Rows have **id**, nullable **title**, **create_time**, **update_time**, their
  status fields, **observed_in_scan**, **last_observed_at**, and nullable
  **last_full_audit_at**. A false observation flag means retained historical
  evidence. Comparing last_full_audit_at with full_audit.id identifies IDs seen
  in that audit.
- **raw_pages** contains only the current scan's original listing pages.
  **observed_conversation_count** counts their unique IDs; **page_count** counts
  listing requests. They may be a small subset of conversations.
  Reconciliation must use the cumulative v0.2 records even when raw pages exist.
- **coverage: "exhaustive"** means the current scan reached a null/absent cursor.
  It describes this scan, not every historical row. **"incremental"** means an
  overlapping prefix stopped with a validated continuation.
  **scan_reason** distinguishes initial/daily/forced/due/count-audit/fallback.
- **scan_started_at** is local UTC scan start; **generated_at** is construction
  time. **watermark** equals scan start, not the newest row timestamp, capture
  time, or proof all prior changes were observed.
- **full_audit** records the latest exhausted scan's ID (its UTC start),
  **started_at**, observed count, page count, and whether every update time was
  usable and nonincreasing. Partial scans carry it unchanged. Exhaustion creates
  a new baseline while retaining historical IDs. An unordered full audit is
  valid exhaustive evidence but cannot authorize future early stopping.
- **overlap_ms** and **audit_interval_ms** are both 604800000 (seven days).
  The daily **cutoff** is previous.watermark minus overlap_ms. Every fetched row
  and ordering within/across pages is validated; stopping requires the page's
  final update time to be strictly older than cutoff. All cutoff ties are
  included. A successful partial scan uses fewer than 100 pages.
- Missing/invalid update evidence, observed disorder or reaching 100 daily pages
  switches the same validated traversal to exhaustion, labeled exhaustive on
  success. Malformed pages, duplicate IDs, invalid/cyclic cursors, empty
  nonterminal pages, HTTP failures or the hard page limit refuse publication.
  Merging never hides these errors.
- **checkpoint_sha256** covers everything except that field. The browser and
  reconciler hash UTF-8 of a typed encoding: null=n; boolean=b0/b1; string=s plus
  JSON string encoding; number=d plus 16 lowercase hex digits of big-endian
  IEEE-754 binary64 (negative zero normalized to zero); array=[ plus
  comma-joined encodings plus ]; object={ plus comma-joined JSON-key/colon/value
  encodings in insertion order plus }. Undefined object fields are omitted;
  undefined array entries/nonfinite values encode as null like JSON serialization.
  The digest binds identity, schema, lineage, cumulative records and scan proof
  against accidental corruption. It is not a signature or protection against
  deliberate re-signing. Trust only unedited, locally generated checkpoints.

Legacy v0.1 files lack account/provenance evidence and cannot authorize early
stopping or automatic cumulative transfer into a v0.2 checkpoint. Supplying one
as the previous checkpoint is refused. Retain legacy files for reconciliation,
independently establish a new exhaustive v0.2 baseline, and review historical
IDs absent from the endpoint rather than silently assigning them to an account.
Legacy numeric records and ISO strings in raw pages remain consumable; legacy
raw pages remain preferred over formerly lossy normalized rows. Duplicate IDs
are rejected rather than deduplicated. Legacy input is labeled
legacy-unverified, never promoted to a trusted baseline.

### Timestamp forms and discovery guarantees

Supported numeric values are finite **Unix epoch seconds**, including fractions,
rounded to milliseconds (half-millisecond ties toward positive infinity).
Milliseconds/microseconds are not auto-detected. Supported ISO forms are
YYYY-MM-DDTHH:mm:ss[.S|.SS|.SSS]Z or the same with numeric ±HH:mm offsets through
±14:00. Dates use the proleptic Gregorian calendar, years 0001–9999; resulting
UTC instants must also be in that range. Calendar dates, hours, minutes, seconds
and offsets must be valid. Unzoned strings, leap seconds, unknown -00:00 offsets,
more than three fractional digits, numeric strings, NaN/infinity and
out-of-range values are invalid.

Valid values become YYYY-MM-DDTHH:mm:ss.sssZ consistently in JSON, CSV and
reconciliation. Null, absent and empty strings are **missing**; other unusable
values are **invalid**. Both yield null normalized times, with distinct
**create_time_status**/**update_time_status** fields. Current raw pages retain
original JSON values. Missing/invalid dates never become today or authorize a
watermark. JSON cannot represent NaN/infinity: synthetic non-JSON evidence may
be refused on reuse instead of becoming trusted. Legacy times normalize to the
same UTC representation; invalid dates cannot resolve ambiguous title matches.

**Conditional daily guarantee:** if a record is visible during scanning and
the entire listing, including its unseen suffix, is nonincreasing by update
time, every new chat, recently updated old chat or delayed addition timestamped
at/after cutoff is fetched. A locally ordered prefix cannot prove unseen suffix
ordering. Old creation dates do not prevent discovery of recent updates.

Just-beyond-cutoff and backdated additions may wait for a full audit; extra
crossing-page rows are incidental, not a wider guarantee. With successful daily
runs and visible, consistently paginated records, forced audits recover
immediately; automatic audits recover within seven days plus at most one daily
scheduling interval (at most eight days). Missed/failed runs extend the bound.
Persistent endpoint omissions or changes during pagination provide no finite
completeness guarantee.

Seven-day defaults are operational choices demonstrated by fixtures, not live
API promises. A 500-chat, 10-item-page fixture needs 50 full listing requests;
sparse additions, a recently updated old chat and a delayed addition inside
overlap take two daily requests, exceeding the predeclared 80% reduction target.
Ties, a one-millisecond-beyond boundary, backdated additions and unseen suffix
disorder demonstrate the need for audits. Dense recent histories may require
exhaustive scans.

Cursor exhaustion verifies only the listing returned by an undocumented
endpoint, not account-wide completeness or an atomic snapshot. Avoid moving,
adding or deleting chats during scans. Pending/completed counts cover known IDs
and existing capture evidence; zero pending does not mean unseen chats or
changes to already archived content were captured. ECT-02 must not interpret
inventory timestamps as content versions or archival freshness.

### Daily update selection and unknown freshness

New captures require a validated ECT-01 v0.2 inventory with project/account binding.
Legacy inventory files remain readable for historical matching, but cannot authorize
capture: first establish an exhaustive v0.2 baseline. Reconciliation generates a
checksummed v0.2 queue with the inventory checksum, exact inventory-file SHA-256,
scan/audit provenance and each selected cumulative listing record.

`reconciliation.json` separates legacy evidence, successful capture completion,
and timestamp agreement. `completed` / `completed_conversation_count` and
`completed_ids.json` now mean a validated complete capture inspected the exact
current listing revision. `freshness_verified_count` counts the completed subset
with timestamp agreement. `archived_conversation_count` counts complete archived
IDs even when a changed listing still needs inspection; `archived_unresolved_count`
counts archived IDs with timestamp disagreement under today's policy. Unmatched
root Markdown (including Codex) is not a missing-chat count.

New and changed listings are fetched first. The listing revision includes ID,
title, creation/update values and timestamp statuses, excluding scan/audit lineage.
Even a one-millisecond update change requests inspection. A successful capture
satisfies that revision: `verified-unchanged` with timestamp agreement, otherwise
`captured-unchanged`. Neither is automatically retried or charged to historical
recovery. A later listing revision queues inspection again. Equal-revision provider
content changes cannot be discovered from listing evidence alone.

Up to ten uncaptured legacy/incomplete IDs are selected per reconciliation in
full-ID lexical order. They follow new/changed listings; successful captures free
those slots on the next run, even with missing/invalid or disagreeing timestamps.
Failed/interrupted captures remain outstanding. Legacy Markdown, raw-only files,
old checkpoint entries and unverified partial bundles never prove completion.
Unknown/deferred counts exclude successful captures of unchanged revisions.
Zero pending still does not establish exhaustive discovery or source freshness.
Absent IDs in partial scans never cause deletion.

Timestamp agreement uses an absolute difference of at most **3600 seconds
(one hour), inclusive**, without rounding into time buckets. Both valid source
update times must be no later than request start. Larger differences, missing or
invalid source times remain `unresolved` diagnostics. Completion does not assert
that a possibly stale endpoint returned every latest message.

New `chat-observation/v3` receipts record the one-hour policy. Historical v1
receipts validate under exact equality, and v2 under their original one-second
policy. Replays preserve receipt bytes; mixed journals are supported. Unknown
schemas, forged freshness, corrupt hashes, identity conflicts and incomplete
bundles still fail closed. Older tooling cannot read v3; retain upgraded tooling.

Reconciliation and watcher diagnostics reassess historical receipts under today's
one-hour tolerance without rewriting them or `current.json`. No recapture is
needed. The report's per-ID `freshness` is the current evaluation; its nested
`current` retains the historical schema/freshness. `freshness_tolerance_seconds`
records the active diagnostic policy. Capture checkpoints count successful exact
listing captures independently of that diagnostic. The watcher and reconciliation
therefore agree about completion while preserving the original evidence.

### Version storage, digest and current lookup

ECT-02 leaves every existing `raw/<id>.json` and root Markdown file in place and
byte-for-byte unchanged. New authoritative captures are additive:

```text
versions/binding.json                         # one project/account per archive
versions/<full-id>/<version>/raw.json          # exact first response UTF-8 JSON
versions/<full-id>/<version>/conversation.md   # derived active-branch reading
versions/<full-id>/<version>/version.json      # identity, renderer, file hashes
versions/<full-id>/observations/<package-sha256>.json
versions/<full-id>/current.json                # derived, verified observation
```

`version` is SHA-256 of the **entire parsed raw JSON**, using ECT-01's typed
encoding with recursively sorted object keys. Arrays retain order, numbers use
binary64 semantics, and no volatile metadata fields are excluded. Source fields,
inactive branches, mapping and provider metadata survive. Duplicate object keys,
nonfinite numbers and integers outside ±(2^53−1) are rejected to avoid ambiguous
equality. Whitespace, object-key ordering and equivalent numeric serialization
do not create versions; the first raw response's exact bytes remain authoritative.
Every bundle additionally hashes its exact raw/Markdown bytes. Same raw content
with different Markdown under `active-branch/v1` is a conflict, not an overwrite.

A changed provider metadata field creates a version even if readable messages
stay the same. An advanced **listing** time with identical fetched raw creates no
duplicate bundle: a separate immutable observation records the attempt, listing,
inventory hashes/provenance, request/capture times, fetched update value/status,
raw/Markdown hashes and freshness. Serialization-only repeats record the newly
observed wire hash; they retain the first raw serialization rather than another
raw copy. Metadata checksums detect corruption, not malicious re-signing. Only
unedited local inventory/queue/browser packages are trusted producer evidence.

Canonical/current means the last complete **capture observation**, ordered by
`request_started_at`, then `captured_at`, then full version digest, then package
SHA-256 (all ascending). Source update times do not order versions: they can be
equal, move backwards or disagree. An out-of-order download cannot rewind current;
a later capture of restored old content points back to its existing bundle.
Local clock accuracy is required for capture ordering; no server revision ID or
atomic server snapshot is claimed. A current bundle may have unresolved freshness.

For verified lookup, use the Ruby API after replacing example paths/identities:

```ruby
require_relative "reconcile_exports"
archive = SnapshotArchive.new(root: "/path/to/archive",
  project_id: "g-p-example", account_id: "account-example")
current = archive.current!("full-conversation-id")
history = archive.observations("full-conversation-id")
metadata = archive.version!("full-conversation-id", "64-character-version-digest")
```

`current!` returns nil for an interrupted missing/stale index and raises for
corruption; `version!` verifies all three bundle files and raises on missing or
different bytes. To restore an older reading **without changing history**, verify
its version, create a fresh destination directory with `Dir.mkdir` (fails if it
already exists), then copy that bundle's three files there. Do not overwrite
legacy paths or edit `current.json`. Copying an older reading does not change
archival freshness or restore messages into ChatGPT; a subsequent real capture
records any provider-side restoration as a new observation.

### Snapshot verification cache

Daily reconciliation enumerates the live namespace and reads authoritative bytes
on every run: binding evidence, all historical and unreferenced bundles for known
inventory IDs, observation journals and current indexes. Exact raw and Markdown
SHA-256 hashes, metadata integrity, complete bundle membership, containment/symlink
checks, receipt provenance/freshness and index checks remain live. Within one
selection or lookup, complete bundle validation is shared; a later call on the
same archive instance starts fresh. No selection/completion decision is cached.

Only successful strict raw parsing/numeric checks, identity/full-mapping checks,
structural digest verification and normalized fetched update time are reusable.
Reconciliation stores derived timestamps, never conversation payloads, in ignored
tooling `.state/snapshot_validation_cache.json`, outside the archive. Keys bind
fresh raw SHA-256, expected structural version and conversation ID; the file binds
project/account archive identity and a SHA-256 fingerprint of the exact
`snapshot_archive.rb` and `reconcile_exports.rb` source bytes plus Ruby/JSON runtime
versions. Changes invalidate reuse, including timestamp and structural encoding helpers.
Moving an otherwise identical archive does not invalidate successful semantics.
Future semantic dependencies must be added to this fingerprint.

The versioned, strictly shaped cache has an integrity checksum and limits of
20,000 entries and 16 MiB. Replacement uses an exclusively created temporary file,
fsync and atomic rename. Missing, damaged, wrong-binding or outdated cache data
falls back to full validation; malformed/foreign existing files are retained with
a diagnostic instead of overwritten. Unsafe symlink, hardlink or nonregular cache
paths are refused without following them. Read/write failures cannot authorize
archive content or suppress archive errors. Remove the cache file to rebuild it;
interrupted publication leaves the prior cache usable. No archive history changes.
Use `CHAT_EXPORT_FULL_VERIFY=1 ruby reconcile_exports.rb` for full raw semantic
verification without reading or publishing the persistent cache. Standalone Ruby
lookups default to full verification; optional `validation_cache_path:` enables
the same reuse with an isolated tooling state path outside the archive.

Cold runs do full semantic work; warm unchanged runs still incur enumeration,
all authoritative reads/hashes and cache load/publication. Changed/new versions
receive full semantic validation while unchanged versions remain reusable.
Checksums detect accidental corruption, not malicious re-signing. The existing
single local writer contract remains required, including for tooling state;
hostile concurrent filesystem mutation is outside these guarantees. Synthetic
correctness checks do not establish the target 10x speedup. Representative-host
performance acceptance remains pending three complete baseline and three warm
new-process measurements, including cache I/O and full reconciliation time.

### Capture races and interruption recovery

The browser binds its current selected account to the queue before fetching,
validates full embedded IDs, renders conservatively and downloads exact raw bytes
with SHA-256 hashes. The watcher validates queue/capture schema, binding, IDs,
hashes, timestamps and full mapping before archive writes. Invalid metadata times
are rejected; missing/invalid **source** times are retained as unresolved evidence.
Conflicting IDs, duplicate keys, malformed mappings, cycles, path traversal and
existing symlink components are refused. Packages do not supply destination paths.
One local writer per tooling/archive pair is required; hostile concurrent filesystem
mutation is outside the path checks' guarantee.

`verified-as-listed` requires valid equal listing/fetched update times, no source
update later than request start, and listing observation before request start.
Other captures retain exactly what was fetched with `unresolved` freshness.
An update racing ahead of the listing, a lagging fetch, or contradictory timestamps
cannot advance freshness. Equal timestamps cannot prove no update happened after
the response or that the provider exposed a consistent snapshot; later inventory
and ECT-01 audits remain necessary. No atomic server or power-loss claim is made.

Ingestion stages raw, Markdown and version metadata under `versions/.incoming/`,
fsyncs individual writes and renames the complete directory into place. Only then
does it install the immutable observation, derived current index and local
`.state/capture_status.json` checkpoint. Files and rename parents are fsynced;
physical media/controller durability across power failure has not been measured.
The checkpoint is a derived cache: raw-only files, download clicks and stale old
status entries cannot establish completion. `ingested` means a complete verified
bundle/index; `completed` additionally requires agreement with the queued listing.

Keep rejected/incomplete downloads and the matching queue/script. Stop the browser,
restart the watcher with that queue, and replay the retained download: identical
staged writes are accepted, missing steps repaired, and no duplicate bundle or
observation is created. Complete observations repair missing/stale valid indexes
and checkpoints on watcher restart. Missing/altered immutable bundle or observation
metadata, invented indexes, and different existing staged bytes fail closed;
inspect the reported paths and recover original evidence rather than editing
hashes or deleting historical versions. Do not regenerate away the matching queue
before draining downloads; queue mismatch is rejected with the download retained.
Partial/unreferenced bundles do not count as complete. Unreferenced staging files
can be retained for investigation; the watcher does not silently delete them.

## 1. Reconcile the existing archive

From your `export-chats-tooling` checkout:

```bash
ruby reconcile_exports.rb
```

The default archive is the sibling `../export-chats-data` directory. Discovery
selects the most recently modified `*Project Inventory.json` in that archive,
including older `AdventureFinder Project Inventory.json` files. An explicit data
path and inventory path may also be supplied as the first and second arguments:

```bash
ruby reconcile_exports.rb /path/to/archive "/path/to/archive/YYYY-MM-DD - ChatGPT <project-id> Project Inventory.json"
```

Use one archive per project. Default commands and `--project adventure-finder`
keep the original paths. [Monster Finder](#monster-finder),
[Finance Automation](#finance-automation), [GM Prep Help](#gm-prep-help),
and [Personal Software](#personal-software) each use their own archive and
checkpoint directories. Keep positional paths for legacy archives only.

Review `.state/reconciliation.json`. Historical matching uses unique normalized
titles or creation dates for duplicate titles, and records its evidence separately.
Such matches remain unknown until bootstrapped; only verified version observations
can skip capture on freshness grounds.

Reconciliation also generates .state/project_inventory_console.js for the next
discovery run and .state/project_batch_console.js, which embeds the exact pending queue into the checked-in browser runner. This avoids all cross-origin localhost requests.

## 2. Start the download watcher

```bash
ruby capture_watch.rb
```

By default it watches `~/Downloads` for completed `AFCHAT_*.json` files. Set `CHAT_EXPORT_DOWNLOAD_DIR` or pass a second positional path if Firefox saves elsewhere.

After startup validation, a normal watcher whose initial reconciled pending queue
is empty reports completion and exits successfully without scanning Downloads or
sleeping. Queue entries, not watcher completion totals, determine this condition.
An initially nonempty watcher continues polling after successful captures. Rerun
reconciliation and restart the watcher to load a newly generated queue.
`--once` intentionally still makes two scans with a short stabilization sleep,
even with an empty queue, and can diagnose leftover downloads.

Rejected files stay in Downloads. Each unchanged file/error is diagnosed once
per watcher process; different errors remain visible, and restarting can report
the rejection again. Stabilization and warning suppression compare device,
inode, mode, size, and full-resolution modification/change times. This detects
normal same-size edits and replacements, including replacements preserving mtime;
it does not detect deliberately forged filesystem metadata. Disappeared paths
are forgotten. Changed files must stabilize and pass full validation again;
unchanged retries also retain normal validation and overwrite checks. Existing
status must be readable JSON with compatible project/account binding when present.
Legacy unbound status is rebuilt too; its old completion entries never authorize
captures.

For every valid package the watcher:

1. verifies project/account, inventory, full conversation identity and hashes;
2. installs a complete raw/Markdown/metadata version and capture observation;
3. verifies current lookup and updates `.state/capture_status.json`;
4. deletes the temporary download package only after successful ingestion.

Stopping it with `Ctrl-C` is safe.

## 3. Smoke-test two conversations

Copy the generated console program:

```bash
pbcopy < .state/project_batch_console.js
```

In the same ChatGPT project's Firefox console, first set a two-chat limit. This intentionally exercises Firefox's multiple-download permission:

```javascript
window.__chatProjectBatchLimit = 2;
```

Then paste the clipboard contents and run it. Firefox may ask whether `chatgpt.com` may download multiple files; allow that before a long run.

Confirm the watcher reports successful ingestion and the archive has complete
`versions/<full-id>/<digest>/` bundles, observations and verified current indexes.
Unresolved freshness still needs the bounded recovery described above. A future
live smoke test requires separate operator authorization; automated tests use
synthetic responses and have not established live API behavior.

## 4. Run the remaining queue

Rerun reconciliation after the smoke test so that successfully ingested IDs disappear from the queue:

```bash
ruby reconcile_exports.rb
pbcopy < .state/project_batch_console.js
```

Clear the smoke-test limit in Firefox, then paste the regenerated console program:

```javascript
delete window.__chatProjectBatchLimit;
```

The runner processes one conversation at a time, defaults to roughly one request per minute, honors `Retry-After`, and uses increasing cooldowns after HTTP 429 responses. It does not use concurrency or alternate sessions.

An HTTP 500 response with JSON `{"detail":"Request timeout"}` leaves that
conversation pending and continues after the normal request spacing, without
retrying it in the same run. Inspect `window.__chatProjectBatchState.fetchFailures`
for affected IDs and titles. This does not mark those conversations captured or
replace their previous snapshots. Other HTTP failures still stop the batch.
Reconcile after the watcher drains, restart the watcher with the new queue, and
paste the regenerated console program to retry only remaining work; replaying the
old console program repeats its original queue. Persistent provider timeouts need
later recovery even when the rest of the batch finishes.

To request a clean stop between conversations:

```javascript
window.__chatProjectBatchStop = true;
```

The browser does not claim a conversation is durably complete merely because it clicked a download link. `capture_watch.rb` plus files already present in `export-chats-data` are authoritative. After any browser interruption, let the watcher drain completed downloads, rerun `ruby reconcile_exports.rb`, and paste the newly generated `.state/project_batch_console.js`.

## 5. Inspect before committing data

After a run, inspect both repositories normally. The tooling repository should
have only ignored `.state/` changes; the data repository should contain additive
`versions/` evidence. Earlier raw/Markdown files must remain unchanged.

If you continue adding manual exports while the batch system is stopped, rerun `ruby reconcile_exports.rb` before restarting so the pending queue incorporates those files.

## Monster Finder

Use the sibling data checkout with its Adventure Finder binding and the
private `projects/monster-finder/.project-id` marker. The marker must match
the project URL and the account must match the existing root archive.
Run one watcher at a time when sharing Downloads.

1. Open Monster Finder in a fresh browser tab and run the plain
   `project_inventory.js` for the initial exhaustive scan. Move its JSON and
   CSV to `../export-chats-data/projects/monster-finder/`. On subsequent scans
   use `.state/monster-finder/project_inventory_console.js`.
2. Run `env -u CHAT_EXPORT_ONLY_LOCAL_DATE ruby reconcile_exports.rb --project monster-finder`.
   Check the selected inventory, coverage and pending counts.
3. Run `ruby capture_watch.rb --project monster-finder` in a second terminal.
   In the same project tab use `.state/monster-finder/project_batch_console.js`
   for the two-chat smoke test before a full batch.
4. After downloads drain, stop the watcher and repeat step 2. Check completion
   and freshness separately. Restart the watcher for each new queue.

## Finance Automation

The browser workflow saves conversations visible in the Finance Automation
ChatGPT project. Codex sessions stored only on the local machine have a
[separate import workflow](README.md#import-local-codex-agent-sessions).

1. In a fresh Firefox tab, open **Finance Automation** and copy the
   `g-p-…` ID from the address bar. Create
   `../export-chats-data/projects/finance-automation/` and save that ID as
   the only line in its private `.project-id` file. The project must use the
   same ChatGPT account as the existing Adventure Finder archive.
2. From the tooling checkout, copy the plain inventory script with
   `pbcopy < project_inventory.js` and run it in that tab's developer console.
   Confirm `exhaustive` coverage and move the downloaded inventory JSON and CSV into
   the Finance Automation archive directory. Use
   `.state/finance-automation/project_inventory_console.js` for later scans.
3. Run `env -u CHAT_EXPORT_ONLY_LOCAL_DATE ruby reconcile_exports.rb --project finance-automation`.
   Confirm the selected inventory and compare known and pending counts.
4. Run `ruby capture_watch.rb --project finance-automation` in a second
   terminal. Use one watcher at a time for shared Downloads. Set
   `window.__chatProjectBatchLimit = 2` in the same project tab, then run the
   script copied with `pbcopy < .state/finance-automation/project_batch_console.js`.
   Check watcher ingestion and the archive's `versions/` and `named/` outputs.
5. After the smoke-test downloads have drained, stop the watcher, rerun step
   3, restart the watcher and copy the regenerated batch script. Run
   `delete window.__chatProjectBatchLimit` in the tab before running the new
   script. After the final downloads drain, stop the watcher and reconcile
   again. Check archived and pending counts and review freshness separately.

## GM Prep Help

Use the same ChatGPT account as the Adventure Finder archive. Run one
watcher at a time against Downloads.

1. Open **GM Prep Help** in a fresh Firefox tab and copy the `g-p-…` ID from
   the address bar. From the tooling checkout, set the ID below and register
   the archive once.

   ```bash
   gm_project_id='PASTE_PROJECT_ID_HERE'
   gm_archive='../export-chats-data/projects/gm-prep-help'
   printf '%s\n' "$gm_project_id" | grep -Eq '^g-p-[a-f0-9]{32}$' &&
     mkdir "$gm_archive" &&
     printf '%s\n' "$gm_project_id" > "$gm_archive/.project-id" &&
     pbcopy < project_inventory.js
   ```

2. Run the copied script in the GM Prep Help tab's Firefox Web Console
   (⌘⌥K). Confirm `exhaustive` coverage and move the downloaded inventory
   JSON and CSV with that project ID into the new archive. Use
   `.state/gm-prep-help/project_inventory_console.js` for later scans.
3. Reconcile the inventory and copy the batch script from the tooling checkout.

   ```bash
   env -u CHAT_EXPORT_ONLY_LOCAL_DATE ruby reconcile_exports.rb --project gm-prep-help &&
     pbcopy < .state/gm-prep-help/project_batch_console.js
   ```

4. In a second terminal, start the watcher from the tooling checkout.

   ```bash
   CHAT_EXPORT_DOWNLOAD_DIR="$HOME/Downloads" ruby capture_watch.rb --project gm-prep-help
   ```

   Set `window.__chatProjectBatchLimit = 2` in the Firefox console before
   pasting and running the batch script. Wait for the browser batch to finish
   and the watcher to ingest both chats, or all pending chats if fewer
   than two. Check the archive's `named/` and `versions/` directories.
5. Stop the watcher with Ctrl-C after downloads drain. Repeat step 3. If IDs
   are still pending, restart the watcher, run
   `delete window.__chatProjectBatchLimit` in Firefox, then paste and run the
   regenerated batch script. After the final downloads drain, stop the watcher
   and reconcile again. Check that **Capture complete** matches **Known
   inventory** and that **Pending IDs** and **Unknown/deferred** are both zero.
   Review freshness separately.

## Personal Software

Use the same ChatGPT account as the Adventure Finder archive. The ECD patch
registers `projects/personal-software/.project-id`; run one watcher at a time
against Downloads.

1. Open **Personal Software** in a fresh Firefox tab. From the tooling checkout,
   copy the plain inventory script with `pbcopy < project_inventory.js`, then
   run it in the tab's Firefox Web Console (⌘⌥K). Confirm `exhaustive` coverage
   and move the downloaded inventory JSON and CSV with that project ID into
   `../export-chats-data/projects/personal-software/`. Use
   `.state/personal-software/project_inventory_console.js` for later scans.
2. Reconcile the inventory and copy the batch script from the tooling checkout.

   ```bash
   env -u CHAT_EXPORT_ONLY_LOCAL_DATE ruby reconcile_exports.rb --project personal-software &&
     pbcopy < .state/personal-software/project_batch_console.js
   ```

3. In a second terminal, start the watcher from the tooling checkout.

   ```bash
   CHAT_EXPORT_DOWNLOAD_DIR="$HOME/Downloads" ruby capture_watch.rb --project personal-software
   ```

   Set `window.__chatProjectBatchLimit = 2` in the Firefox console before
   pasting and running the batch script. Wait for the browser batch to finish
   and the watcher to ingest both chats, or all pending chats if fewer
   than two. Check the archive's `named/` and `versions/` directories.
4. Stop the watcher with Ctrl-C after downloads drain. Repeat step 2. If IDs
   are still pending, restart the watcher, run
   `delete window.__chatProjectBatchLimit` in Firefox, then paste and run the
   regenerated batch script. After the final downloads drain, stop the watcher
   and reconcile again. Check that **Capture complete** matches **Known
   inventory** and that **Pending IDs** and **Unknown/deferred** are both zero.
   Review freshness separately.
