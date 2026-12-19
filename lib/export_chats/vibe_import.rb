# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'time'

module ExportChats
  # Imports a Vibe chat export directory into an ECD repository.
  #
  # The importer reads each chat-*.json file, renders readable Markdown in the
  # existing ECD style, copies the raw JSON byte-for-byte, and copies any
  # referenced attachments into vibe/files/<chat-id>/.
  #
  # Attributes:
  # source - Path to the Vibe chat export directory.
  # target - Path to the ECD repository root.
  # dry_run - When true, plan the import without writing any files.
  class VibeImport
    class AlreadyPresentError < StandardError; end
    class ConflictError < StandardError; end
    class MissingAttachmentError < StandardError; end

    attr_reader :source, :target, :dry_run

    def initialize(source:, target:, dry_run: false)
      @source = source
      @target = target
      @dry_run = dry_run

      raise ArgumentError, "Source directory not found: #{@source}" unless Dir.exist?(@source)
      raise ArgumentError, "Target directory not found: #{@target}" unless Dir.exist?(@target)
    end

    def run
      chat_files = Dir.glob(File.join(@source, 'chat-*.json')).sort
      raise ArgumentError, "No chat-*.json files found in #{@source}" if chat_files.empty?

      result = { imported: 0, skipped: 0, failed: 0, attachments_copied: 0, plans: [], errors: [] }

      chat_files.each do |chat_file|
        begin
          plan = build_plan(chat_file)
          if @dry_run
            result[:plans] << plan
            result[:imported] += 1
          else
            write_chat(plan)
            result[:imported] += 1
            result[:attachments_copied] += plan[:attachment_paths].size
          end
        rescue AlreadyPresentError
          result[:skipped] += 1
        rescue StandardError => e
          result[:failed] += 1
          result[:errors] << { file: File.basename(chat_file), error: e.message }
        end
      end

      result
    end

    private

    def build_plan(chat_file)
      messages = JSON.parse(File.read(chat_file))
      raise ArgumentError, "Chat file is empty: #{chat_file}" if messages.empty?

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

      raise AlreadyPresentError, "Raw file already exists: #{raw_path}" if File.exist?(raw_path)
      raise ConflictError, "Markdown exists without raw file: #{markdown_path}" if File.exist?(markdown_path)

      existing_attachments = attachment_paths.select { |path| File.exist?(path) }
      unless existing_attachments.empty?
        raise ConflictError, "Attachment already exists: #{existing_attachments.join(', ')}"
      end

      {
        chat_id: chat_id,
        chat_file: chat_file,
        raw_path: raw_path,
        markdown_path: markdown_path,
        markdown_content: render_markdown(messages),
        attachment_sources: attachment_sources,
        attachment_paths: attachment_paths
      }
    end

    def write_chat(plan)
      dirs = [
        File.dirname(plan[:raw_path]),
        File.dirname(plan[:markdown_path]),
        plan[:attachment_paths].map { |path| File.dirname(path) }
      ].flatten.uniq

      created_dirs = []
      written_files = []

      begin
        dirs.each do |dir|
          next if Dir.exist?(dir)

          FileUtils.mkdir_p(dir)
          created_dirs << dir
        end

        FileUtils.cp(plan[:chat_file], plan[:raw_path])
        written_files << plan[:raw_path]

        File.write(plan[:markdown_path], plan[:markdown_content])
        written_files << plan[:markdown_path]

        plan[:attachment_paths].each_with_index do |destination, index|
          FileUtils.cp(plan[:attachment_sources][index], destination)
          written_files << destination
        end
      rescue StandardError
        written_files.each { |path| File.delete(path) if File.exist?(path) }
        created_dirs.reverse_each do |dir|
          Dir.rmdir(dir) if Dir.exist?(dir) && Dir.empty?(dir)
        end
        raise
      end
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
