# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'time'

module ExportChats
  # Imports or updates Vibe chats in an ECD repository.
  #
  # The importer reads each chat-*.json file, renders readable Markdown in the
  # existing ECD style, copies the raw JSON byte-for-byte, and copies any
  # referenced attachments into vibe/files/<chat-id>/.
  #
  # A chat is skipped only when the raw JSON, rendered Markdown, and every
  # attachment already match the source export. Otherwise the chat is updated
  # in place so later exports with more messages are reflected in the archive.
  #
  # Vibe exports deleted chats as empty chat-*.json tombstones. Chat IDs
  # passed via expected_empty are counted as ignored instead of failed when
  # their export file is empty; empty chats that are not listed still fail.
  #
  # Attributes:
  # source - Path to the Vibe chat export directory.
  # target - Path to the ECD repository root.
  # dry_run - When true, plan the import without writing any files.
  # expected_empty - Chat IDs whose empty export tombstones are expected.
  class VibeImport
    class AlreadyPresentError < StandardError; end
    class ConflictError < StandardError; end
    class MissingAttachmentError < StandardError; end

    # Raised when a chat-*.json file contains no messages. Vibe emits these
    # tombstones for chats deleted in the app.
    class EmptyChatError < StandardError
      attr_reader :chat_id

      def initialize(chat_file)
        @chat_id = File.basename(chat_file, '.json').sub(/\Achat-/, '')
        super("Chat file is empty: #{chat_file}")
      end
    end

    attr_reader :source, :target, :dry_run, :expected_empty

    def initialize(source:, target:, dry_run: false, expected_empty: [])
      @source = source
      @target = target
      @dry_run = dry_run
      @expected_empty = Array(expected_empty).map(&:to_s)

      raise ArgumentError, "Source directory not found: #{@source}" unless Dir.exist?(@source)
      raise ArgumentError, "Target directory not found: #{@target}" unless Dir.exist?(@target)
    end

    # Lists the chat IDs of empty chat-*.json tombstones in a Vibe export,
    # sorted by file name. Unparsable files are skipped; they still fail
    # loudly during import.
    def self.empty_chat_ids(source)
      raise ArgumentError, "Source directory not found: #{source}" unless Dir.exist?(source)

      Dir.glob(File.join(source, 'chat-*.json')).sort.map do |chat_file|
        begin
          chat_id = File.basename(chat_file, '.json').sub(/\Achat-/, '')
          JSON.parse(File.read(chat_file)).empty? ? chat_id : nil
        rescue JSON::ParserError
          nil
        end
      end.compact
    end

    # Reads an expected-empty allowlist: one chat ID per line. Blank lines and
    # lines starting with '#' are ignored. Fails closed when the file is
    # missing so a typo cannot silently disable the allowlist.
    def self.load_expected_empty(path)
      raise ArgumentError, "Expected-empty file not found: #{path}" unless File.file?(path)

      File.readlines(path).map(&:strip).reject do |line|
        line.empty? || line.start_with?('#')
      end
    end

    def run
      chat_files = Dir.glob(File.join(@source, 'chat-*.json')).sort
      raise ArgumentError, "No chat-*.json files found in #{@source}" if chat_files.empty?

      result = {
        imported: 0,
        updated: 0,
        skipped: 0,
        failed: 0,
        ignored_empty: 0,
        ignored_empty_ids: [],
        attachments_copied: 0,
        plans: [],
        errors: []
      }

      chat_files.each do |chat_file|
        begin
          plan = build_plan(chat_file)
          if @dry_run
            result[:plans] << plan
            result[plan[:update] ? :updated : :imported] += 1
          else
            write_chat(plan)
            result[plan[:update] ? :updated : :imported] += 1
            result[:attachments_copied] += plan[:attachment_paths].size
          end
        rescue AlreadyPresentError
          result[:skipped] += 1
        rescue EmptyChatError => e
          if expected_empty?(e.chat_id)
            result[:ignored_empty] += 1
            result[:ignored_empty_ids] << e.chat_id
          else
            result[:failed] += 1
            result[:errors] << { file: File.basename(chat_file), error: e.message }
          end
        rescue StandardError => e
          result[:failed] += 1
          result[:errors] << { file: File.basename(chat_file), error: e.message }
        end
      end

      result
    end

    private

    def expected_empty?(chat_id)
      @expected_empty.include?(chat_id)
    end

    def build_plan(chat_file)
      messages = JSON.parse(File.read(chat_file))
      raise EmptyChatError.new(chat_file) if messages.empty?

      chat_id = messages.first['chatId'].to_s
      raise ArgumentError, "Missing chatId in #{chat_file}" if chat_id.empty?

      raw_path = File.join(@target, 'vibe', 'raw', "#{chat_id}.json")
      markdown_path = File.join(
        @target,
        'vibe',
        'named',
        "#{derive_date(messages)} - #{derive_title(messages)} [#{chat_id[0, 8]}].md"
      )
      attachment_names = collect_attachment_names(messages)
      attachment_sources = attachment_names.map do |name|
        File.join(@source, "chat-#{chat_id}-files", name)
      end
      missing = attachment_sources.reject { |path| File.exist?(path) }
      raise MissingAttachmentError, "Missing attachment(s): #{missing.join(', ')}" unless missing.empty?

      attachment_paths = attachment_names.map do |name|
        File.join(@target, 'vibe', 'files', chat_id, name)
      end

      raw_exists = File.exist?(raw_path)
      markdown_exists = File.exist?(markdown_path)
      markdown_content = render_markdown(messages)
      raw_up_to_date = raw_exists && File.binread(raw_path) == File.binread(chat_file)
      markdown_up_to_date = markdown_exists && File.read(markdown_path) == markdown_content
      attachments_up_to_date = attachments_match_sources?(attachment_sources, attachment_paths)

      if raw_up_to_date && markdown_up_to_date && attachments_up_to_date
        raise AlreadyPresentError, "Chat already up to date: #{raw_path}"
      end

      raise ConflictError, "Markdown exists without raw file: #{markdown_path}" if !raw_exists && markdown_exists

      update = raw_exists

      unless update
        existing_attachments = attachment_paths.select { |path| File.exist?(path) }
        unless existing_attachments.empty?
          raise ConflictError, "Attachment already exists: #{existing_attachments.join(', ')}"
        end
      end

      {
        chat_id: chat_id,
        chat_file: chat_file,
        raw_path: raw_path,
        markdown_path: markdown_path,
        markdown_content: markdown_content,
        attachment_sources: attachment_sources,
        attachment_paths: attachment_paths,
        update: update
      }
    end

    def write_chat(plan)
      dirs = [
        File.dirname(plan[:raw_path]),
        File.dirname(plan[:markdown_path]),
        plan[:attachment_paths].map { |path| File.dirname(path) }
      ].flatten.uniq

      created_dirs = []

      begin
        dirs.each do |dir|
          next if Dir.exist?(dir)

          FileUtils.mkdir_p(dir)
          created_dirs << dir
        end

        atomic_copy(plan[:chat_file], plan[:raw_path])
        atomic_write(plan[:markdown_path], plan[:markdown_content])

        plan[:attachment_paths].each_with_index do |destination, index|
          atomic_copy(plan[:attachment_sources][index], destination)
        end
      rescue StandardError
        created_dirs.reverse_each do |dir|
          Dir.rmdir(dir) if Dir.exist?(dir) && Dir.empty?(dir)
        end
        raise
      end
    end

    def attachments_match_sources?(attachment_sources, attachment_paths)
      attachment_paths.each_with_index.all? do |destination, index|
        next false unless File.exist?(destination)

        Digest::SHA256.file(destination).hexdigest == Digest::SHA256.file(attachment_sources[index]).hexdigest
      end
    end

    def atomic_copy(source, destination)
      temp_path = "#{destination}.tmp-#{Process.pid}-#{object_id}"
      FileUtils.cp(source, temp_path)
      File.rename(temp_path, destination)
    rescue StandardError
      File.delete(temp_path) if File.exist?(temp_path)
      raise
    end

    def atomic_write(destination, content)
      temp_path = "#{destination}.tmp-#{Process.pid}-#{object_id}"
      File.write(temp_path, content)
      File.rename(temp_path, destination)
    rescue StandardError
      File.delete(temp_path) if File.exist?(temp_path)
      raise
    end

    def derive_date(messages)
      first = messages.first
      created_at = first['createdAt']
      raise ArgumentError, 'Missing createdAt on first message' if created_at.nil?

      timezone = first.dig('context', 'turnClock', 'timeZone') || 'America/New_York'
      old_tz = ENV['TZ']
      ENV['TZ'] = timezone
      Time.parse(created_at).strftime('%Y-%m-%d')
    ensure
      ENV['TZ'] = old_tz
    end

    def derive_title(messages)
      first_user = messages.find { |message| message['role'] == 'user' }
      content = first_user ? first_user['content'].to_s : ''
      line = content.lines.map(&:strip).find { |candidate| !candidate.empty? } || ''
      line = line.gsub(/\s+/, ' ').strip

      words = line.split(' ')
      title = ''
      words.each do |word|
        candidate = title.empty? ? word : "#{title} #{word}"
        break if candidate.length > 60

        title = candidate
      end
      title = words.first[0, 60] if title.empty? && words.first

      title = title.gsub('/', '')
      title.strip.empty? ? 'Untitled' : title.strip
    end

    def render_markdown(messages)
      blocks = messages.each_with_index.map do |message, index|
        role = message['role'].to_s
        content = message['content'].to_s.chomp
        attachments = message['files'] || []

        block = "## Message #{index + 1}\n\n### #{role.capitalize}\n\n#{content}\n"
        if attachments.any?
          block += "\n**Attachments**\n"
          block += attachments.map { |file| "- #{file['name']}" }.join("\n")
          block += "\n"
        end
        block += "\n---\n"
        block
      end

      blocks.join("\n")
    end

    def collect_attachment_names(messages)
      names = []
      messages.each do |message|
        (message['files'] || []).each do |file|
          name = file['name']
          names << name if name && !names.include?(name)
        end
      end
      names
    end
  end
end
