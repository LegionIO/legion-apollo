# frozen_string_literal: true

require 'spec_helper'
require 'sequel'
require 'sequel/extensions/migration'

RSpec.describe 'Apollo::Local ingest' do
  let(:db) { Sequel.sqlite }

  before do
    Legion::Apollo::Local.shutdown if Legion::Apollo::Local.started?

    local_db = db
    migration_path = File.expand_path('../../../../lib/legion/apollo/local/migrations', __dir__)
    Sequel::Migrator.run(local_db, migration_path, table: :schema_migrations_apollo_local)

    stub_const('Legion::Data::Local', Module.new do
      extend self

      define_method(:connected?) { true }
      define_method(:connection) { local_db }
      define_method(:register_migrations) { |**_| nil }
    end)

    Legion::Apollo::Local.start
  end

  after { Legion::Apollo::Local.shutdown }

  it 'inserts a knowledge entry' do
    result = Legion::Apollo::Local.ingest(content: 'Ruby is great', tags: %w[ruby])
    expect(result[:success]).to be true
    expect(result[:mode]).to eq(:local)
    expect(result[:id]).to be_a(Integer)
  end

  it 'stores content and tags' do
    Legion::Apollo::Local.ingest(content: 'Hello world', tags: %w[greeting])
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:content]).to eq('Hello world')
    expect(row[:raw_content]).to eq('Hello world')
    expect(Legion::JSON.load(row[:tags])).to eq(['greeting'])
  end

  it 'stores verbatim raw_content separately from indexed content' do
    Legion::Apollo::Local.ingest(
      content:     'Searchable summary',
      raw_content: 'Original source transcript',
      tags:        %w[source]
    )

    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:content]).to eq('Searchable summary')
    expect(row[:raw_content]).to eq('Original source transcript')
  end

  it 'falls back to indexed content when raw_content is nil or blank' do
    Legion::Apollo::Local.ingest(content: 'Nil raw fallback', raw_content: nil, tags: %w[source])
    Legion::Apollo::Local.ingest(content: 'Blank raw fallback', raw_content: '   ', tags: %w[source])

    rows = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).order(:id).all
    expect(rows.map { |row| row[:raw_content] }).to eq(['Nil raw fallback', 'Blank raw fallback'])
  end

  it 'strips null bytes before storing content and raw_content' do
    Legion::Apollo::Local.ingest(
      content:     "Searchable\u0000summary",
      raw_content: "Original\u0000source",
      tags:        %w[source]
    )

    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:content]).to eq('Searchablesummary')
    expect(row[:raw_content]).to eq('Originalsource')
  end

  it 'scrubs invalid UTF-8 before storing content' do
    invalid = +"Invalid \xC3 text"
    invalid.force_encoding(Encoding::UTF_8)

    result = Legion::Apollo::Local.ingest(content: invalid, tags: %w[encoding])

    expect(result[:success]).to be true
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:content]).to eq('Invalid  text')
  end

  it 'normalizes tags before storing them' do
    Legion::Apollo::Local.ingest(content: 'Bond note', tags: ['Team Bond', 'team bond', 'Bond!'])

    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(Legion::JSON.load(row[:tags])).to eq(%w[team_bond bond_])
  end

  it 'deduplicates by content hash' do
    Legion::Apollo::Local.ingest(content: 'same content', tags: %w[a])
    result = Legion::Apollo::Local.ingest(content: 'same content', tags: %w[b])
    expect(result[:mode]).to eq(:deduplicated)
    expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).count).to eq(1)
  end

  it 'deduplicates concurrent ingests after both embeddings complete' do
    entered = Queue.new
    release = Queue.new
    stub_const('Legion::LLM', Module.new)
    allow(Legion::LLM).to receive(:can_embed?).and_return(true)
    allow(Legion::LLM).to receive(:embed) do |_text|
      entered << true
      release.pop
      { vector: [1.0, 0.0] }
    end
    writers = Array.new(2) { Thread.new { Legion::Apollo::Local.ingest(content: 'same content') } }
    2.times { expect(entered.pop(timeout: 5)).to be true }
    2.times { release << true }

    results = writers.map(&:value)
    expect(results.map { |result| result[:mode] }).to contain_exactly(:local, :deduplicated)
    expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).count).to eq(1)
  ensure
    2.times { release << true }
    writers&.each(&:join)
  end

  it 'sets expires_at based on retention_years setting' do
    Legion::Apollo::Local.ingest(content: 'test expiry', tags: [])
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expires = Time.parse(row[:expires_at])
    expected_min = Time.now.utc + (4.9 * 365.25 * 24 * 3600)
    expect(expires).to be > expected_min
  end

  it 'stores temporal validity windows' do
    Legion::Apollo::Local.ingest(
      content:    'Timed fact',
      tags:       %w[time],
      valid_from: '2026-04-01T00:00:00Z',
      valid_to:   '2026-04-30T23:59:59Z'
    )

    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:valid_from]).to eq('2026-04-01T00:00:00.000Z')
    expect(row[:valid_to]).to eq('2026-04-30T23:59:59.000Z')
  end

  it 'ignores unparseable temporal validity windows' do
    Legion::Apollo::Local.ingest(
      content:    'Bad temporal fact',
      tags:       %w[time],
      valid_from: 'not a date',
      valid_to:   'also not a date'
    )

    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:valid_from]).to be_nil
    expect(row[:valid_to]).to be_nil
  end

  it 'stores embedding as nil when LLM is unavailable' do
    expect(Legion::Apollo::Local.log).not_to receive(:info).with(a_string_including('operation=local api=embed'))
    Legion::Apollo::Local.ingest(content: 'no embedding', tags: [])
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:embedding]).to be_nil
    expect(row[:embedded_at]).to be_nil
  end

  it 'marks the normalized byte count immediately before embedding and skips duplicate content' do
    stub_const('Legion::LLM', Module.new)
    allow(Legion::LLM).to receive(:can_embed?).and_return(true)
    marker = 'action=gaia_llm_call source=legion-apollo operation=local api=embed input_bytes=5'
    allow(Legion::Apollo::Local.log).to receive(:info).and_call_original
    expect(Legion::Apollo::Local.log).to receive(:info).with(marker).once.ordered
    expect(Legion::LLM).to receive(:embed).with('café').once.ordered.and_return(vector: [0.6, 0.8])

    2.times do
      expect(Legion::Apollo::Local.ingest(content: "ca\u0000fé")).to include(success: true)
    end
  end

  it 'stores embedding when LLM is available' do
    stub_const('Legion::LLM', Module.new do
      extend self

      define_method(:can_embed?) { true }
      define_method(:embed) { |_text, **_| { vector: Array.new(1024, 0.1), model: 'test' } }
    end)

    Legion::Apollo::Local.ingest(content: 'with embedding', tags: [])
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:embedding]).not_to be_nil
    expect(row[:embedded_at]).not_to be_nil
    parsed = Legion::JSON.load(row[:embedding])
    expect(parsed.size).to eq(1024)
  end

  it 'allows another write to finish while ingest and upsert embeddings are waiting' do
    entered = Queue.new
    release = Queue.new
    stub_const('Legion::LLM', Module.new)
    allow(Legion::LLM).to receive(:can_embed?).and_return(true)
    allow(Legion::LLM).to receive(:embed) do |text|
      if text.start_with?('slow')
        entered << text
        release.pop
      end
      { vector: [1.0, 0.0] }
    end

    writers = [
      Thread.new { Legion::Apollo::Local.ingest(content: 'slow ingest') },
      Thread.new { Legion::Apollo::Local.upsert(content: 'slow upsert', tags: ['upsert']) }
    ]
    expect(entered.pop(timeout: 5)).not_to be_nil
    expect(entered.pop(timeout: 5)).not_to be_nil
    fast_writer = Thread.new { Legion::Apollo::Local.ingest(content: 'fast write') }
    expect(fast_writer.join(5)).to eq(fast_writer)
    expect(fast_writer.value).to include(success: true)
  ensure
    2.times { release << true }
    writers&.each(&:join)
    fast_writer&.join
  end

  it 'rolls back the base row when FTS sync fails' do
    allow(Legion::Data::Model::Local::Apollo::KnowledgeFts).to receive(:on).and_raise(Sequel::DatabaseError,
                                                                                      'fts failure')

    result = Legion::Apollo::Local.ingest(content: 'broken fts write', tags: %w[test])

    expect(result[:success]).to be false
    expect(result[:error]).to eq('fts failure')
    expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).count).to eq(0)
  end

  it 'returns not_started when not started' do
    Legion::Apollo::Local.shutdown
    result = Legion::Apollo::Local.ingest(content: 'test', tags: [])
    expect(result).to eq({ success: false, error: :not_started })
  end

  it 'stores access_scope defaulting to global' do
    Legion::Apollo::Local.ingest(content: 'default scope fact', tags: %w[test])
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:access_scope]).to eq('global')
  end

  it 'stores explicit access_scope when provided' do
    Legion::Apollo::Local.ingest(content: 'private fact', tags: %w[test], access_scope: 'private')
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:access_scope]).to eq('private')
  end

  it 'stores identity fields when Identity::Process is resolved' do
    stub_const('Legion::Identity::Process', Module.new do
      extend self

      define_method(:identity_hash) do
        { canonical_name: 'alice', db_principal_id: 42, db_identity_id: 99 }
      end
    end)

    Legion::Apollo::Local.ingest(content: 'identity fact', tags: %w[test])
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:identity_canonical_name]).to eq('alice')
    expect(row[:identity_principal_id]).to eq(42)
    expect(row[:identity_id]).to eq(99)
  end

  it 'omits nil identity fields when Identity::Process has no resolved identity' do
    stub_const('Legion::Identity::Process', Module.new do
      extend self

      define_method(:identity_hash) do
        { canonical_name: nil, db_principal_id: nil, db_identity_id: nil }
      end
    end)

    Legion::Apollo::Local.ingest(content: 'anon fact', tags: %w[test])
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:identity_canonical_name]).to be_nil
    expect(row[:identity_principal_id]).to be_nil
    expect(row[:identity_id]).to be_nil
  end

  it 'allows caller to override identity fields explicitly' do
    stub_const('Legion::Identity::Process', Module.new do
      extend self

      define_method(:identity_hash) do
        { canonical_name: 'alice', db_principal_id: 42, db_identity_id: 99 }
      end
    end)

    Legion::Apollo::Local.ingest(content: 'override fact', tags: %w[test],
                                 identity_canonical_name: 'bob',
                                 identity_principal_id: 7, identity_id: 8)
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first
    expect(row[:identity_canonical_name]).to eq('bob')
    expect(row[:identity_principal_id]).to eq(7)
    expect(row[:identity_id]).to eq(8)
  end
end
