#!/usr/bin/env ruby
# frozen_string_literal: true

require "fileutils"
require "json"

require_relative "reconcile_exports"

class ProjectRegistryError < StandardError; end

# Load and enforce a private, generation-aware registry of ChatGPT projects.
# Project names are labels only; full project IDs and isolated paths are identity.
class ProjectRegistry
  SCHEMA = "chat-export-project-registry/v1"
  MAX_BYTES = 1_048_576
  MAX_PROJECTS = 100
  SLUG_PATTERN = /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/
  PROJECT_ID_PATTERN = /\Ag-p-[a-f0-9]{32}\z/
  IDENTITY_STATE_FILES = %w[
    pending_ids.json capture_status.json reconciliation.json completed_ids.json
  ].freeze

  attr_reader :path, :data_repo, :state_root, :entries

  # Read and validate registry JSON without changing archives or checkpoint state.
  # Raises ProjectRegistryError, SnapshotArchiveError, JSON::ParserError, or file errors.
  def initialize(path:, data_repo: DEFAULT_DATA_REPO, state_root: STATE_DIR)
    @path = File.expand_path(path)
    @data_repo = File.expand_path(data_repo)
    @state_root = File.expand_path(state_root)
    @entries = []
    load!
  end

  # Return the entry for one exact slug or raise ProjectRegistryError.
  def find(slug)
    entry = @entries.find { |candidate| candidate.fetch("slug") == slug }
    raise ProjectRegistryError, "unknown project slug: #{slug}" unless entry
    entry
  end

  # Resolve every requested slug before callers start work; reject empty/duplicate selections.
  # Returns entries in operator-selected order and raises ProjectRegistryError on failure.
  def select(slugs)
    raise ProjectRegistryError, "select at least one project slug" if slugs.empty?
    if slugs.uniq.length != slugs.length
      raise ProjectRegistryError, "duplicate project slug in selection"
    end
    slugs.map { |slug| find(slug) }
  end

  # Return isolated ExportReconciler/CaptureWatch keywords for a prepared entry.
  # Revalidates marker, archive, account, and state bindings before returning them.
  def options(entry)
    validate_entry!(entry, root: root_binding, prepared: true)
    {
      data_repo: archive_path(entry),
      state_dir: state_path(entry),
      expected_project: entry.fetch("project_id")
    }
  end

  # Validate the registry, root account binding, and all existing archive/state evidence.
  # Missing archives are reported as pending; conflicts raise before any caller writes.
  def validate!
    root = root_binding
    @entries.each { |entry| validate_entry!(entry, root: root, prepared: false) }
    true
  end

  # Return "prepared" or "pending" after validate! has checked the entry.
  def status(entry)
    Dir.exist?(archive_path(entry)) ? "prepared" : "pending"
  end

  # Create missing generation archives and markers after validating every entry first.
  # Existing correct preparations are idempotent; conflicts and I/O errors roll back new writes.
  def prepare!
    root = root_binding
    @entries.each { |entry| validate_entry!(entry, root: root, prepared: false) }

    projects_root = File.join(@data_repo, "projects")
    projects_root_existed = Dir.exist?(projects_root)
    created_files = []
    created_dirs = []

    begin
      @entries.each do |entry|
        archive = archive_path(entry)
        next if Dir.exist?(archive)

        created_dirs << archive
        FileUtils.mkdir_p(archive)
        marker = marker_path(entry)
        File.open(marker, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
          created_files << marker
          file.write("#{entry.fetch("project_id")}\n")
          file.fsync
        end
      end
      @entries.each { |entry| validate_entry!(entry, root: root, prepared: true) }
    rescue StandardError, Interrupt
      created_files.reverse_each do |path|
        File.delete(path) if File.exist?(path) || File.symlink?(path)
      end
      created_dirs.reverse_each do |path|
        Dir.rmdir(path) if Dir.exist?(path) && Dir.children(path).empty?
      end
      if !projects_root_existed && Dir.exist?(projects_root) && Dir.children(projects_root).empty?
        Dir.rmdir(projects_root)
      end
      raise
    end

    true
  end

  # Return the isolated archive path for an entry; does not access the filesystem.
  def archive_path(entry)
    File.join(@data_repo, "projects", entry.fetch("slug"))
  end

  # Return the isolated checkpoint path for an entry; does not access the filesystem.
  def state_path(entry)
    File.join(@state_root, entry.fetch("slug"))
  end

  # Return the project marker path for an entry; does not access the filesystem.
  def marker_path(entry)
    File.join(archive_path(entry), ".project-id")
  end

  private

  # Parse the bounded registry document and validate its exact schema and unique identities.
  # Returns nil after populating @entries; malformed or ambiguous input raises.
  def load!
    assert_safe_existing_file(@path)
    if File.size(@path) > MAX_BYTES
      raise ProjectRegistryError, "project registry exceeds #{MAX_BYTES} bytes"
    end

    document = SnapshotArchive.parse(File.binread(@path))
    unless document.is_a?(Hash) && document.keys.sort == %w[projects schema] &&
        document.fetch("schema") == SCHEMA
      raise ProjectRegistryError, "expected schema #{SCHEMA} with only schema and projects"
    end

    rows = document.fetch("projects")
    unless rows.is_a?(Array) && rows.length.between?(1, MAX_PROJECTS)
      raise ProjectRegistryError, "projects must contain 1..#{MAX_PROJECTS} entries"
    end

    @entries = rows.each_with_index.map do |row, index|
      validate_entry_shape(row, "project entry #{index + 1}")
    end.freeze
    assert_unique_identities!
    nil
  end

  # Validate one entry's exact fields, display label, full ID, and generation slug suffix.
  # Returns the frozen entry or raises ProjectRegistryError with a field-specific message.
  def validate_entry_shape(row, label)
    unless row.is_a?(Hash) && row.keys.sort == %w[name project_id slug]
      raise ProjectRegistryError, "#{label} must contain only name, project_id, and slug"
    end

    slug = row.fetch("slug")
    name = row.fetch("name")
    project_id = row.fetch("project_id")
    unless slug.is_a?(String) && slug.length.between?(1, 80) && SLUG_PATTERN.match?(slug)
      raise ProjectRegistryError, "#{label} has an unsafe slug"
    end
    unless project_id.is_a?(String) && PROJECT_ID_PATTERN.match?(project_id)
      raise ProjectRegistryError, "#{label} has an invalid project_id"
    end
    unless slug.end_with?("-#{project_id[4, 8]}")
      raise ProjectRegistryError, "#{label} slug must end with -#{project_id[4, 8]}"
    end
    unless name.is_a?(String) && name == name.strip && !name.empty? && name.length <= 120 &&
        !name.match?(/[\u0000-\u001f\u007f]/)
      raise ProjectRegistryError, "#{label} has an invalid display name"
    end

    row.freeze
  end

  # Reject duplicate slugs and duplicate full project IDs across the registry.
  # Returns nil or raises ProjectRegistryError before any archive preparation.
  def assert_unique_identities!
    %w[slug project_id].each do |field|
      values = @entries.map { |entry| entry.fetch(field) }
      if values.uniq.length != values.length
        raise ProjectRegistryError, "duplicate #{field} in project registry"
      end
    end
    nil
  end

  # Read and verify the root archive binding that authorizes the shared ChatGPT account.
  # Returns the sealed binding or raises on missing, unsafe, corrupt, or wrongly shaped evidence.
  def root_binding
    path = File.join(@data_repo, "versions", "binding.json")
    assert_safe_existing_file(path)
    binding = SnapshotArchive.verify!(SnapshotArchive.parse(File.binread(path)))
    unless binding.is_a?(Hash) && binding.fetch("schema") == "chat-archive-binding/v1"
      raise ProjectRegistryError, "invalid root archive binding"
    end
    SnapshotArchive.identity!(binding.fetch("project_id"))
    SnapshotArchive.identity!(binding.fetch("account_id"))
    binding
  end

  # Validate one entry's contained paths, marker, archive binding, account, and state binding.
  # Missing archives are allowed only when prepared is false; returns whether archive exists.
  def validate_entry!(entry, root:, prepared:)
    validate_entry_shape(entry, "selected project")
    archive = archive_path(entry)
    state = state_path(entry)
    marker = marker_path(entry)
    assert_contained(archive, File.join(@data_repo, "projects"))
    assert_contained(state, @state_root)
    [archive, state, marker].each { |path| assert_no_symlink_components(path) }

    project_id = entry.fetch("project_id")
    if root.fetch("project_id") == project_id
      raise ProjectRegistryError, "registry project repeats the root archive project"
    end

    archive_present = File.exist?(archive)
    if prepared && !archive_present
      raise ProjectRegistryError, "project archive is not prepared: #{entry.fetch("slug")}"
    end
    if archive_present
      raise ProjectRegistryError, "project archive is not a directory: #{archive}" unless Dir.exist?(archive)
      validate_marker!(entry)
      validate_archive_binding!(entry, root)
    end
    validate_state_binding!(entry, root)
    archive_present
  end

  # Require an existing regular marker whose bytes exactly match the registry project ID.
  # Returns nil and never rewrites a conflicting or unsafe marker.
  def validate_marker!(entry)
    marker = marker_path(entry)
    assert_safe_existing_file(marker)
    expected = "#{entry.fetch("project_id")}\n"
    return nil if File.binread(marker) == expected

    raise ProjectRegistryError, "project marker conflicts with registry: #{marker}"
  end

  # Verify any existing archive version binding against the entry and shared root account.
  # Returns nil; missing bindings for nonempty versions and all identity conflicts raise.
  def validate_archive_binding!(entry, root)
    archive = archive_path(entry)
    versions = File.join(archive, "versions")
    binding_path = File.join(versions, "binding.json")
    [versions, binding_path].each { |path| assert_no_symlink_components(path) }

    if File.exist?(binding_path)
      assert_safe_existing_file(binding_path)
      binding = SnapshotArchive.verify!(SnapshotArchive.parse(File.binread(binding_path)))
      unless binding.is_a?(Hash) && binding.fetch("schema") == "chat-archive-binding/v1" &&
          binding.fetch("project_id") == entry.fetch("project_id") &&
          binding.fetch("account_id") == root.fetch("account_id")
        raise ProjectRegistryError, "archive binding conflicts with registry or root account: #{binding_path}"
      end
    elsif Dir.exist?(versions) && Dir.children(versions).any? { |name| !name.start_with?(".") }
      raise ProjectRegistryError, "archive versions lack a binding: #{versions}"
    end
    nil
  end

  # Refuse unbound nonempty checkpoint directories and verify all available identity files.
  # Returns nil for absent/empty state or matching evidence; conflicts raise before reuse.
  def validate_state_binding!(entry, root)
    state = state_path(entry)
    return nil unless File.exist?(state)
    raise ProjectRegistryError, "project state is not a directory: #{state}" unless Dir.exist?(state)
    return nil if Dir.children(state).empty?

    identity_files = IDENTITY_STATE_FILES.select do |name|
      File.file?(File.join(state, name))
    end
    if identity_files.empty?
      raise ProjectRegistryError, "project state is nonempty but unbound: #{state}"
    end

    identity_files.each do |name|
      path = File.join(state, name)
      assert_safe_existing_file(path)
      value = SnapshotArchive.parse(File.binread(path))
      unless value.is_a?(Hash) && value.fetch("project_id") == entry.fetch("project_id")
        raise ProjectRegistryError, "project state identity conflict: #{path}"
      end
      if value.key?("account_id") && value.fetch("account_id") != root.fetch("account_id")
        raise ProjectRegistryError, "project state account conflict: #{path}"
      end
      SnapshotArchive.verify!(value) if value.key?("sha256")
    end
    nil
  end

  # Require a path to remain inside its intended archive or state root.
  # Returns nil or raises ProjectRegistryError on traversal or escaping paths.
  def assert_contained(path, root)
    return nil if path == root || path.start_with?(root + "/")

    raise ProjectRegistryError, "path escapes allowed root: #{path}"
  end

  # Reject every symlink component from the supplied absolute path to the filesystem root.
  # Missing path components are allowed; returns nil or raises ProjectRegistryError.
  def assert_no_symlink_components(path)
    current = path
    loop do
      raise ProjectRegistryError, "symlink path refused: #{current}" if File.symlink?(current)
      parent = File.dirname(current)
      break if parent == current
      current = parent
    end
    nil
  end

  # Require an existing regular file with no symlink components.
  # Returns nil or raises ProjectRegistryError before reading sensitive registry/archive data.
  def assert_safe_existing_file(path)
    assert_no_symlink_components(path)
    return nil if File.file?(path)

    raise ProjectRegistryError, "required regular file is missing or unsafe: #{path}"
  end
end
