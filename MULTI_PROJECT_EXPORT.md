# Multi-project registry exports

This opt-in workflow exports any chosen set of generation-specific ChatGPT
projects through a private JSON registry. It reuses the existing inventory,
reconciliation, browser capture, watcher, and snapshot archive implementations.
Legacy positional paths and `--project` commands are unchanged.

## Identity and safety contract

- A display name is only a label. The full `g-p-...` project ID is the identity.
- Every registry slug must end in `-<first-8-hex-of-project-id>`. A replacement
  project with the same name therefore receives a new archive and state path.
- Registry JSON is private operator input. Keep it in gitignored `.state/`; do
  not commit project IDs or the registry to the public tooling repository.
- `prepare` creates only missing `projects/<slug>/` archives and `.project-id`
  markers in the sibling ECD checkout. It refuses unmarked archives, conflicting
  markers/bindings, duplicate identities, unsafe paths, and unbound state.
- Every selected slug is preflighted before multi-project reconciliation starts.
  A failure stops the run before the next project; completed work remains resumable.
- Run one browser batch and one capture watcher at a time. Request spacing and
  429 cooldowns continue to apply within each batch; do not parallelize projects.

## Registry format

The schema is `chat-export-project-registry/v1`. Each entry has exactly `slug`,
`name`, and `project_id`. This synthetic example shows the required generation
suffix; use the separate private JSON supplied by the operator for real IDs.

```json
{
  "schema": "chat-export-project-registry/v1",
  "projects": [
    {
      "slug": "example-11111111",
      "name": "Example",
      "project_id": "g-p-11111111111111111111111111111111"
    }
  ]
}
```

## One-time setup

Apply the tooling patch first, then install the private registry and prepare the
new archive generations:

```bash
cd ~/code/export-chats-tooling &&
mkdir -p .state &&
test -d .state && test ! -L .state &&
test ! -e .state/project-registry.json &&
cp ~/Downloads/ect-projects.json .state/project-registry.json &&
chmod 600 .state/project-registry.json &&
ruby bin/chat_projects validate &&
ruby bin/chat_projects prepare &&
ruby bin/chat_projects validate
```

`validate` is read-only. `prepare` is idempotent for correctly prepared entries.
If either command reports a conflict, stop and inspect it; do not edit an archive
binding or marker merely to make the conflict disappear.

## Export one project

Run these steps for each selected slug, finishing one project before starting the
next. Set `slug` and `project_id` from the private registry. The project ID must
exactly match the ID in the open project's URL.

```bash
slug='replace-with-registry-slug'
project_id='g-p-replace-with-full-project-id'
cd ~/code/export-chats-tooling
```

### 1. Create the initial exhaustive inventory

Copy and run the plain inventory script:

```bash
pbcopy < project_inventory.js
```

Open the exact ChatGPT project in a fresh authenticated browser tab, paste the
script into its developer console, and run it. Confirm the reported project ID
and `coverage: "exhaustive"`. The initial run must be exhaustive because this
generation has no previous checkpoint.

Move the downloaded JSON and CSV pair into the generation archive. This checks
both files before moving either and never intentionally overwrites an existing
inventory:

```bash
archive="../export-chats-data/projects/$slug"
json=$(ls -t "$HOME/Downloads/"*"ChatGPT $project_id Project Inventory.json" 2>/dev/null | head -1)
csv="${json%.json}.csv"
json_dest="$archive/$(basename "$json")"
csv_dest="$archive/$(basename "$csv")"
test -n "$json" && test -f "$json" && test -f "$csv" && test -d "$archive" &&
  test ! -e "$json_dest" && test ! -e "$csv_dest" &&
  mv -n "$json" "$csv" "$archive/" &&
  test ! -e "$json" && test ! -e "$csv"
```

If any preflight check fails, nothing is moved. If a filesystem error interrupts
the move itself, stop and inspect both source and destination before retrying.

### 2. Reconcile and copy the batch script

```bash
ruby bin/chat_projects reconcile "$slug" &&
  pbcopy < ".state/$slug/project_batch_console.js"
```

Review the selected inventory, coverage, known count, pending count, and
unknown/deferred count. The command also prints the inventory and generated
script paths. For later incremental inventories, use
`.state/$slug/project_inventory_console.js` rather than the plain script.

### 3. Start the single watcher

In a dedicated second terminal:

```bash
cd ~/code/export-chats-tooling
CHAT_EXPORT_DOWNLOAD_DIR="$HOME/Downloads" ruby bin/chat_projects watch "$slug"
```

Do not start another project's watcher against the same Downloads directory.

### 4. Smoke-test two chats

In the same project browser console used for the batch script, set:

```javascript
window.__chatProjectBatchLimit = 2;
```

Paste and run the generated batch script. Wait until the watcher has ingested
both chats, or all pending chats when fewer than two exist. Inspect the
archive's `versions/` and `named/` output and investigate any rejected download.

### 5. Run the full batch

Stop only the watcher process with Ctrl-C in its dedicated terminal. Reconcile
again to incorporate the smoke-test captures and regenerate the queue/script:

```bash
ruby bin/chat_projects reconcile "$slug" &&
  pbcopy < ".state/$slug/project_batch_console.js"
```

Restart the watcher with the same command. In the browser console clear the
smoke-test limit, then paste and run the newly regenerated script:

```javascript
delete window.__chatProjectBatchLimit;
```

The existing runner retrieves conversations sequentially with approximately
60-second spacing and increasing 429 cooldowns. Keep the Mac awake and do not
start another exporter against the account.

### 6. Drain, stop, and verify

After the browser batch finishes, wait for the watcher to ingest all completed
downloads. Stop only the watcher process, then run:

```bash
ruby bin/chat_projects reconcile "$slug"
```

If IDs remain pending, start a fresh watcher and use the newly regenerated
batch script; reconciliation always replaces the previous generated runners.
Final acceptance requires **Capture complete = Known inventory**, **Pending IDs
= 0**, and **Unknown/deferred = 0**. Review freshness and inventory coverage
separately; zero pending alone does not prove discovery completeness.

## Reconcile a chosen set together

After the selected inventories have been moved into their respective archives,
this command preflights every slug before reconciling the first:

```bash
ruby bin/chat_projects reconcile SLUG_ONE SLUG_TWO SLUG_THREE
```

It does not automate browser inventory/capture or start watchers. Continue to
perform the browser and watcher steps one project at a time as described above.

## Final checks and recovery

```bash
ruby bin/chat_projects validate &&
ruby bin/chat_projects reconcile SLUG_ONE SLUG_TWO SLUG_THREE &&
git -C ../export-chats-data status --short &&
git status --short
```

Rejected `AFCHAT_*.json` packages remain in Downloads for diagnosis and replay.
Do not delete them or bypass queue/project/account validation. Interrupted
captures remain eligible after reconciliation. New archive evidence is additive;
existing raw files, markers, bindings, and versions must remain unchanged.

Run the focused and existing regression tests after applying the patch:

```bash
ruby -I. test/project_registry_test.rb
ruby -I. test/reconcile_exports_test.rb
ruby -I. test/snapshot_archive_test.rb
ruby -I. test/capture_watch_test.rb
ruby -I. test/import_codex_sessions_test.rb
node --test test/project_inventory.test.js
```
