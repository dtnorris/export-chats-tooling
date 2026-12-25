# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "open3"
require "rbconfig"
require "fileutils"
require "json"

require_relative "../project_registry"
require_relative "../capture_watch"

# Exercise private registry preparation and the real multi-project CLI in isolation.
# All archives, checkouts, downloads, and conversations are synthetic temporary data.
class ProjectRegistryTest < Minitest::Test
  REGISTRY_SCHEMA = "chat-export-project-registry/v1"
  INVENTORY_SCHEMA = "adventurefinder-chat-project-inventory/v0.2"
  ROOT_ID = "g-p-00000000000000000000000000000000"
  ALPHA_ID = "g-p-11111111111111111111111111111111"
  BETA_ID = "g-p-22222222222222222222222222222222"
  ALPHA_SLUG = "shared-name-11111111"
  BETA_SLUG = "shared-name-22222222"
  ACCOUNT_ID = "account-test"
  CREATE = "2026-01-01T00:00:00.000Z"
  UPDATE = "2026-10-09T12:00:00.000Z"
  SCAN = "2026-10-10T12:00:00.000Z"
  CAPTURE = "2026-10-12T12:00:00.000Z"

  # Build isolated tooling/data checkouts and a verified synthetic root account binding.
  def setup
    @root = File.realpath(Dir.mktmpdir("project-registry-test-"))
    @tooling = File.join(@root, "tooling")
    @data = File.join(@root, "export-chats-data")
    @downloads = File.join(@root, "downloads")
    FileUtils.mkdir_p([@tooling, File.join(@tooling, "bin"), @data, @downloads])

    source = File.expand_path("..", __dir__)
    %w[
      project_registry.rb reconcile_exports.rb snapshot_archive.rb capture_watch.rb
      named_exports.rb project_inventory.js project_batch_export.js
    ].each do |name|
      FileUtils.cp(File.join(source, name), File.join(@tooling, name))
    end
    FileUtils.cp(File.join(source, "bin", "chat_projects"), File.join(@tooling, "bin", "chat_projects"))

    root_archive = SnapshotArchive.new(root: @data, project_id: ROOT_ID, account_id: ACCOUNT_ID)
    FileUtils.mkdir_p(File.join(@data, "versions"))
    File.binwrite(root_binding_path, JSON.pretty_generate(root_archive.binding) + "\n")

    @registry = File.join(@tooling, ".state", "project-registry.json")
    FileUtils.mkdir_p(File.dirname(@registry))
    write_registry(default_entries)
  end

  # Remove only this test's synthetic root.
  def teardown
    FileUtils.remove_entry(@root)
  end

  # Return two different project IDs with the same display name and generation slugs.
  def default_entries
    [
      { "slug" => ALPHA_SLUG, "name" => "Shared Name", "project_id" => ALPHA_ID },
      { "slug" => BETA_SLUG, "name" => "Shared Name", "project_id" => BETA_ID }
    ]
  end

  # Write exact registry JSON to the default private state path.
  def write_registry(entries)
    File.binwrite(@registry, JSON.pretty_generate({
      "schema" => REGISTRY_SCHEMA, "projects" => entries
    }) + "\n")
  end

  # Return the synthetic root binding path.
  def root_binding_path
    File.join(@data, "versions", "binding.json")
  end

  # Run the real CLI in the isolated tooling checkout with no real account access.
  # Returns stdout, stderr, and process status for positive and negative assertions.
  def run_cli(*args)
    env = { "CHAT_EXPORT_DOWNLOAD_DIR" => @downloads, "CHAT_EXPORT_ONLY_LOCAL_DATE" => nil }
    Open3.capture3(env, RbConfig.ruby, File.join(@tooling, "bin", "chat_projects"), *args, chdir: @tooling)
  end

  # Assert a CLI command succeeds and return its output streams with failure diagnostics.
  def assert_cli_success(*args)
    stdout, stderr, status = run_cli(*args)
    assert status.success?, "#{args.join(" ")} failed\nstdout: #{stdout}\nstderr: #{stderr}"
    [stdout, stderr]
  end

  # Assert a CLI command fails and return its output streams with success diagnostics.
  def assert_cli_failure(*args)
    stdout, stderr, status = run_cli(*args)
    refute status.success?, "#{args.join(" ")} unexpectedly succeeded\nstdout: #{stdout}\nstderr: #{stderr}"
    [stdout, stderr]
  end

  # Read one synthetic JSON evidence file.
  def read_json(path)
    JSON.parse(File.binread(path))
  end

  # Write a signed exhaustive one-conversation inventory into a prepared project archive.
  # Returns the inventory path; account and conversation ID are injectable for negative tests.
  def write_inventory(slug:, project_id:, account_id: ACCOUNT_ID, conversation_id: "shared-chat")
    row = {
      "id" => conversation_id, "title" => "Synthetic #{conversation_id}",
      "create_time" => CREATE, "update_time" => UPDATE
    }
    record = row.merge(
      "create_time_status" => "valid", "update_time_status" => "valid",
      "observed_in_scan" => true, "last_observed_at" => SCAN, "last_full_audit_at" => SCAN
    )
    inventory = {
      "schema" => INVENTORY_SCHEMA, "producer" => "project_inventory.js/ECT-01",
      "project_id" => project_id, "account_id" => account_id,
      "scan_started_at" => SCAN, "generated_at" => SCAN, "watermark" => SCAN,
      "coverage" => "exhaustive", "scan_reason" => "forced",
      "overlap_ms" => 604_800_000, "audit_interval_ms" => 604_800_000,
      "cutoff" => nil, "page_count" => 1,
      "known_conversation_count" => 1, "observed_conversation_count" => 1,
      "conversations" => [record], "raw_pages" => [{ "items" => [row], "cursor" => nil }],
      "full_audit" => {
        "id" => SCAN, "started_at" => SCAN, "observed_count" => 1,
        "page_count" => 1, "ordered" => true, "timestamps_usable" => true
      }
    }
    inventory["checkpoint_sha256"] = Digest::SHA256.hexdigest(
      ReconcileHelpers.checkpoint_encoding(inventory)
    )
    path = File.join(@data, "projects", slug, "2026-10-10 - ChatGPT #{project_id} Project Inventory.json")
    File.binwrite(path, JSON.pretty_generate(inventory) + "\n")
    path
  end

  # Build a valid capture package for the first pending entry in a reconciled queue.
  # Returns a Hash with exact raw/Markdown hashes and trusted queue/listing bindings.
  def capture_package(queue, text:)
    entry = queue.fetch("pending").first
    id = entry.fetch("id")
    raw = {
      "id" => id, "title" => entry.fetch("listing").fetch("title"),
      "create_time" => CREATE, "update_time" => UPDATE,
      "current_node" => "active",
      "mapping" => {
        "root" => { "id" => "root", "parent" => nil, "children" => ["active"], "message" => nil },
        "active" => {
          "id" => "active", "parent" => "root", "children" => [],
          "message" => {
            "author" => { "role" => "user" },
            "content" => { "content_type" => "text", "parts" => [text] }
          }
        }
      }
    }
    raw_text = JSON.generate(raw)
    markdown = "## Message 1\n\n### User\n\n#{text}\n"
    {
      "schema" => SnapshotArchive::CAPTURE_SCHEMA,
      "project_id" => queue.fetch("project_id"), "account_id" => queue.fetch("account_id"),
      "queue_sha256" => queue.fetch("sha256"), "entry" => entry,
      "conversation_id" => id, "renderer" => SnapshotArchive::RENDERER, "message_count" => 1,
      "request_started_at" => CAPTURE, "captured_at" => CAPTURE,
      "raw_json" => raw_text, "raw_sha256" => Digest::SHA256.hexdigest(raw_text),
      "markdown" => markdown, "markdown_sha256" => Digest::SHA256.hexdigest(markdown)
    }
  end

  # Verify pending validation, idempotent preparation, distinct markers, and root preservation.
  def test_validate_and_prepare_create_isolated_generations
    stdout, = assert_cli_success("validate")
    assert_includes stdout, "pending"
    original_root = File.binread(root_binding_path)

    assert_cli_success("prepare")
    assert_equal "#{ALPHA_ID}\n", File.binread(File.join(@data, "projects", ALPHA_SLUG, ".project-id"))
    assert_equal "#{BETA_ID}\n", File.binread(File.join(@data, "projects", BETA_SLUG, ".project-id"))
    refute Dir.exist?(File.join(@tooling, ".state", ALPHA_SLUG))
    refute Dir.exist?(File.join(@tooling, ".state", BETA_SLUG))

    assert_cli_success("prepare")
    stdout, = assert_cli_success("validate")
    assert_includes stdout, "prepared"
    assert_equal original_root, File.binread(root_binding_path)
  end

  # Verify duplicate identities and non-generation slugs fail before creating any archive.
  def test_invalid_registries_fail_before_writes
    duplicate_id = default_entries
    duplicate_id[1] = duplicate_id[1].merge("slug" => "other-11111111", "project_id" => ALPHA_ID)
    write_registry(duplicate_id)
    assert_cli_failure("prepare")
    refute Dir.exist?(File.join(@data, "projects"))

    other_id = "g-p-11111111#{"2" * 24}"
    duplicate_slug = [default_entries[0], default_entries[0].merge("project_id" => other_id)]
    write_registry(duplicate_slug)
    assert_cli_failure("prepare")
    refute Dir.exist?(File.join(@data, "projects"))

    write_registry([default_entries[0].merge("slug" => "shared-name")])
    assert_cli_failure("prepare")
    refute Dir.exist?(File.join(@data, "projects"))
  end

  # Verify an unmarked existing archive blocks the whole preparation without adopting it.
  def test_existing_unmarked_archive_blocks_entire_prepare
    archive = File.join(@data, "projects", ALPHA_SLUG)
    FileUtils.mkdir_p(archive)
    kept = File.join(archive, "keep.txt")
    File.binwrite(kept, "keep")

    _stdout, stderr = assert_cli_failure("prepare")
    assert_includes stderr, "required regular file is missing or unsafe"
    assert_equal "keep", File.binread(kept)
    refute File.exist?(File.join(archive, ".project-id"))
    refute Dir.exist?(File.join(@data, "projects", BETA_SLUG))
  end

  # Verify a conflicting marker is reported and never overwritten by validation or preparation.
  def test_conflicting_marker_is_never_overwritten
    assert_cli_success("prepare")
    marker = File.join(@data, "projects", ALPHA_SLUG, ".project-id")
    File.binwrite(marker, "#{BETA_ID}\n")

    assert_cli_failure("validate")
    assert_cli_failure("prepare")
    assert_equal "#{BETA_ID}\n", File.binread(marker)
  end

  # Verify selection preflight and reconciliation keep project queues and scripts isolated.
  def test_reconcile_preflights_selection_and_isolates_state
    assert_cli_success("prepare")
    write_inventory(slug: ALPHA_SLUG, project_id: ALPHA_ID)
    write_inventory(slug: BETA_SLUG, project_id: BETA_ID)
    original_root = File.binread(root_binding_path)

    assert_cli_failure("reconcile", ALPHA_SLUG, "missing")
    refute Dir.exist?(File.join(@tooling, ".state", ALPHA_SLUG))

    assert_cli_success("reconcile", ALPHA_SLUG)
    alpha_queue = read_json(File.join(@tooling, ".state", ALPHA_SLUG, "pending_ids.json"))
    assert_equal ALPHA_ID, alpha_queue.fetch("project_id")
    refute Dir.exist?(File.join(@tooling, ".state", BETA_SLUG))

    assert_cli_success("reconcile", ALPHA_SLUG, BETA_SLUG)
    beta_queue = read_json(File.join(@tooling, ".state", BETA_SLUG, "pending_ids.json"))
    assert_equal BETA_ID, beta_queue.fetch("project_id")
    assert_includes File.binread(File.join(@tooling, ".state", ALPHA_SLUG, "project_batch_console.js")), ALPHA_ID
    assert_includes File.binread(File.join(@tooling, ".state", BETA_SLUG, "project_batch_console.js")), BETA_ID
    assert_equal original_root, File.binread(root_binding_path)
  end

  # Verify a wrong-account inventory fails before checkpoint or archive binding writes.
  def test_wrong_account_inventory_fails_without_state
    assert_cli_success("prepare")
    write_inventory(slug: ALPHA_SLUG, project_id: ALPHA_ID, account_id: "other-account")

    assert_cli_failure("reconcile", ALPHA_SLUG)
    refute Dir.exist?(File.join(@tooling, ".state", ALPHA_SLUG))
    refute File.exist?(File.join(@data, "projects", ALPHA_SLUG, "versions", "binding.json"))
  end

  # Verify the watcher refuses another project's queue before creating capture status.
  def test_watch_rejects_cross_project_queue
    assert_cli_success("prepare")
    write_inventory(slug: ALPHA_SLUG, project_id: ALPHA_ID)
    assert_cli_success("reconcile", ALPHA_SLUG)

    beta_state = File.join(@tooling, ".state", BETA_SLUG)
    FileUtils.mkdir_p(beta_state)
    FileUtils.cp(
      File.join(@tooling, ".state", ALPHA_SLUG, "pending_ids.json"),
      File.join(beta_state, "pending_ids.json")
    )
    _stdout, stderr = assert_cli_failure("watch", "--once", BETA_SLUG)
    assert_includes stderr, "project state identity conflict"
    refute File.exist?(File.join(beta_state, "capture_status.json"))
  end

  # Exercise two real CLI capture journeys with one shared synthetic conversation ID.
  # Verifies ingestion, named Markdown, final empty queues, and cross-project byte isolation.
  def test_two_project_capture_journey
    assert_cli_success("prepare")
    write_inventory(slug: ALPHA_SLUG, project_id: ALPHA_ID)
    write_inventory(slug: BETA_SLUG, project_id: BETA_ID)
    assert_cli_success("reconcile", ALPHA_SLUG, BETA_SLUG)
    original_root = File.binread(root_binding_path)
    alpha_raw = nil

    [[ALPHA_SLUG, ALPHA_ID], [BETA_SLUG, BETA_ID]].each do |slug, project_id|
      state = File.join(@tooling, ".state", slug)
      queue = read_json(File.join(state, "pending_ids.json"))
      download = File.join(@downloads, "AFCHAT_#{slug}.json")
      File.binwrite(download, JSON.generate(capture_package(queue, text: "Hello from #{slug}")))

      assert_cli_success("watch", "--once", slug)
      refute File.exist?(download)
      archive = File.join(@data, "projects", slug)
      binding = read_json(File.join(archive, "versions", "binding.json"))
      assert_equal project_id, binding.fetch("project_id")
      assert_equal ACCOUNT_ID, binding.fetch("account_id")
      named = Dir.glob(File.join(archive, "named", "*.md"))
      assert_equal 1, named.length
      assert_includes File.binread(named.first), "Hello from #{slug}"

      assert_cli_success("reconcile", slug)
      final_queue = read_json(File.join(state, "pending_ids.json"))
      assert_empty final_queue.fetch("pending")

      if slug == ALPHA_SLUG
        raw_paths = Dir.glob(File.join(archive, "versions", "shared-chat", "*", "raw.json"))
        assert_equal 1, raw_paths.length
        alpha_raw = [raw_paths.first, File.binread(raw_paths.first)]
      end
    end

    assert_equal alpha_raw[1], File.binread(alpha_raw[0])
    assert_equal original_root, File.binread(root_binding_path)
  end
end
