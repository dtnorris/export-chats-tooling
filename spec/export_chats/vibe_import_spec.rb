# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'securerandom'
require 'tmpdir'

require 'export_chats/vibe_import'

RSpec.describe ExportChats::VibeImport do
  def create_chat(source, chat_id, messages, attachments: {})
    File.write(File.join(source, "chat-#{chat_id}.json"), JSON.generate(messages))

    attachments.each do |name, content|
      dir = File.join(source, "chat-#{chat_id}-files")
      FileUtils.mkdir_p(dir)
      File.binwrite(File.join(dir, name), content)
    end
  end

  def message(role:, content:, created_at:, files: [])
    {
      'id' => SecureRandom.uuid,
      'chatId' => '193ee842-8992-4560-9878-06059c27b059',
      'role' => role,
      'content' => content,
      'createdAt' => created_at,
      'files' => files
    }
  end

  let(:source) { Dir.mktmpdir }
  let(:target) { Dir.mktmpdir }
  let(:chat_id) { '193ee842-8992-4560-9878-06059c27b059' }
  let(:created_at) { '2026-12-19T19:17:32.576Z' }

  after do
    FileUtils.remove_entry(source)
    FileUtils.remove_entry(target)
  end

  describe '#run' do
    it 'renders markdown in the ECD style' do
      messages = [
        message(role: 'user', content: "What is the answer?\n", created_at: created_at),
        message(role: 'assistant', content: "42.\n", created_at: created_at)
      ]
      create_chat(source, chat_id, messages)

      result = described_class.new(source: source, target: target).run

      expect(result[:imported]).to eq(1)
      expect(result[:failed]).to eq(0)

      markdown_path = File.join(target, 'vibe', 'named', '2026-12-19 - What is the answer? [193ee842].md')
      expect(File.exist?(markdown_path)).to be true
      expect(File.read(markdown_path)).to eq(
        <<~MARKDOWN
          ## Message 1

          ### User

          What is the answer?

          ---

          ## Message 2

          ### Assistant

          42.

          ---
        MARKDOWN
      )
    end

    it 'derives the title from the first user message' do
      long_title = 'A very long title that goes on and on and should be truncated at sixty characters exactly'
      messages = [
        message(role: 'user', content: long_title, created_at: created_at)
      ]
      create_chat(source, chat_id, messages)

      described_class.new(source: source, target: target).run

      named_dir = File.join(target, 'vibe', 'named')
      expect(Dir.children(named_dir)).to contain_exactly(
        a_string_starting_with('2026-12-19 - A very long title that goes on and')
      )
    end

    it 'copies attachments byte-for-byte' do
      attachment_name = 'sample.png'
      attachment_content = 'fake image bytes'
      messages = [
        message(
          role: 'user',
          content: 'See this',
          created_at: created_at,
          files: [{ 'type' => 'image', 'name' => attachment_name }]
        )
      ]
      create_chat(source, chat_id, messages, attachments: { attachment_name => attachment_content })

      described_class.new(source: source, target: target).run

      destination = File.join(target, 'vibe', 'files', chat_id, attachment_name)
      expect(File.binread(destination)).to eq(attachment_content)
    end

    it 'is idempotent' do
      messages = [
        message(role: 'user', content: 'Hello', created_at: created_at)
      ]
      create_chat(source, chat_id, messages)

      importer = described_class.new(source: source, target: target)
      importer.run
      result = importer.run

      expect(result[:imported]).to eq(0)
      expect(result[:updated]).to eq(0)
      expect(result[:skipped]).to eq(1)
    end

    it 'updates an existing chat when the source gains a message' do
      initial_messages = [
        message(role: 'user', content: 'Hello', created_at: created_at)
      ]
      create_chat(source, chat_id, initial_messages)

      importer = described_class.new(source: source, target: target)
      importer.run

      updated_messages = [
        message(role: 'user', content: 'Hello', created_at: created_at),
        message(role: 'assistant', content: 'Hi there', created_at: created_at)
      ]
      create_chat(source, chat_id, updated_messages)

      result = importer.run

      expect(result[:imported]).to eq(0)
      expect(result[:updated]).to eq(1)
      expect(result[:skipped]).to eq(0)

      raw_path = File.join(target, 'vibe', 'raw', "#{chat_id}.json")
      expect(File.read(raw_path)).to include('Hi there')

      markdown_path = File.join(target, 'vibe', 'named', '2026-12-19 - Hello [193ee842].md')
      expect(File.read(markdown_path)).to include('Hi there')
    end

    it 'fails closed when an attachment is missing' do
      messages = [
        message(
          role: 'user',
          content: 'See this',
          created_at: created_at,
          files: [{ 'type' => 'image', 'name' => 'missing.png' }]
        )
      ]
      create_chat(source, chat_id, messages)

      result = described_class.new(source: source, target: target).run

      expect(result[:failed]).to eq(1)
      expect(Dir.exist?(File.join(target, 'vibe'))).to be false
    end
  end

  describe '.empty_chat_ids' do
    it 'lists empty tombstone chat IDs' do
      tombstone_id = SecureRandom.uuid
      messages = [
        message(role: 'user', content: 'Hello', created_at: created_at)
      ]
      create_chat(source, chat_id, messages)
      File.write(File.join(source, "chat-#{tombstone_id}.json"), '[]')

      expect(described_class.empty_chat_ids(source)).to eq([tombstone_id])
    end

    it 'fails closed when the source directory is missing' do
      expect { described_class.empty_chat_ids(File.join(source, 'nonexistent')) }
        .to raise_error(ArgumentError, /Source directory not found/)
    end
  end

  describe '.load_expected_empty' do
    it 'reads chat IDs skipping comments and blank lines' do
      path = File.join(source, 'expected_empty.txt')
      File.write(path, "# deleted 2026-12-27\n\n#{chat_id}\n")

      expect(described_class.load_expected_empty(path)).to eq([chat_id])
    end

    it 'fails closed on a missing file' do
      expect { described_class.load_expected_empty(File.join(source, 'missing.txt')) }
        .to raise_error(ArgumentError, /Expected-empty file not found/)
    end
  end

  describe '#run with expected_empty' do
    it 'ignores tombstones listed as expected empty' do
      File.write(File.join(source, "chat-#{chat_id}.json"), '[]')

      result = described_class.new(source: source, target: target, expected_empty: [chat_id]).run

      expect(result[:ignored_empty]).to eq(1)
      expect(result[:ignored_empty_ids]).to eq([chat_id])
      expect(result[:failed]).to eq(0)
    end

    it 'still fails on an unexpected empty chat' do
      File.write(File.join(source, "chat-#{chat_id}.json"), '[]')

      result = described_class.new(source: source, target: target).run

      expect(result[:ignored_empty]).to eq(0)
      expect(result[:failed]).to eq(1)
      expect(result[:errors].first[:error]).to include('Chat file is empty')
    end
  end
end
