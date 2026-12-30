# frozen_string_literal: true

require 'spec_helper'
require 'sequel'
require 'sequel/extensions/migration'
require 'tmpdir'

RSpec.describe Legion::Apollo::Local, 'private GAIA state' do
  let(:db) { Sequel.sqlite }
  let(:agent) { "a:#{'a' * 62}" }
  let(:other_agent) { "a:#{'b' * 62}" }
  let(:owner) { "i:#{'1' * 62}" }
  let(:other_owner) { "i:#{'2' * 62}" }
  let(:family) { %w[gaia response-attribution] }
  let(:tags) { family + [agent, owner] }

  before do
    described_class.shutdown if described_class.started?
    Sequel::Migrator.run(db, Legion::Apollo::Local::MIGRATION_PATH)
    stub_const('Legion::Data::Local', Module.new)
    allow(Legion::Data::Local).to receive_messages(connected?: true, connection: db, register_migrations: nil)
    Legion::Apollo.start
  end

  after do
    Legion::Apollo.shutdown
    db.disconnect
  end

  def save_snapshot(content: 'synthetic evidence', tags: self.tags, access_scope: 'local', **)
    described_class.write_entry(content: content, tags: tags, source_channel: 'gaia', access_scope: access_scope, **)
  end

  context 'when a local writer is already active' do
    around do |example|
      Dir.mktmpdir('apollo-contention') do |dir|
        @path = File.join(dir, 'local.sqlite3')
        example.run
      end
    end

    let(:db) do
      Sequel.sqlite(@path, max_connections: 1).tap { |connection| connection.run('PRAGMA journal_mode=WAL') }
    end

    it 'waits for the writer before changing the full-text index and acknowledges the new value' do
      expect(save_snapshot(content: 'first reading')).to include(success: true)
      locked = Queue.new
      release = Queue.new
      waited = false
      db.synchronize do |connection|
        connection.busy_handler do |attempt|
          waited = true
          release << true if attempt.zero?
          sleep 0.001
          attempt < 1000
        end
      end
      other = Sequel.sqlite(@path)
      writer = Thread.new do
        other.transaction(mode: :immediate) do
          locked << true
          release.pop(timeout: 3)
        end
      end
      expect(locked.pop(timeout: 3)).to be(true)
      expect(db).to receive(:transaction).with(hash_including(mode: :immediate)).and_call_original
      expect(save_snapshot(content: 'second reading')).to include(success: true, mode: :updated)
      expect(waited).to be(true)
      expect(described_class.gaia_entries(tags: tags)[:results]).to contain_exactly(include(content: 'second reading'))
    ensure
      release << true if release
      writer&.value
      other&.disconnect
    end
  end

  it 'restores only the exact agent and optional owner, including expired barriers, despite a public tag cap' do
    Legion::Settings[:apollo][:max_tags] = 1
    Legion::Settings[:apollo][:local][:tag_query_limit] = 1
    [agent, other_agent].product([owner, other_owner]).each do |agent_key, owner_key|
      expect(save_snapshot(tags: ['gaia_lifecycle', agent_key, owner_key], access_scope: 'private',
                           expires_at: '2000-01-01T00:00:00.000Z')).to include(success: true, mode: :inserted)
    end
    expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).count).to eq(4)
    expect(described_class.gaia_entries(tags: ['gaia_lifecycle', agent])).to include(success: true, count: 2)
    scoped = described_class.gaia_entries(tags: ['gaia_lifecycle', other_agent, owner])
    expect(scoped[:count]).to eq(1)
    expect(Legion::JSON.load(scoped[:results].first[:tags])).to contain_exactly('gaia_lifecycle', other_agent, owner)
  end

  it 'rejects missing or ambiguous selectors and generic knowledge lookups through recovery' do
    [[], family, [agent], [owner], [agent, 'ruby'], family + [agent.upcase], family + [agent, other_agent],
     tags + [other_owner], family + ['a:short']].each do |selector|
      expect(described_class.gaia_entries(tags: selector)).to eq(success: false, error: :private_gaia_state)
    end
  end

  it 'erases only approved records within one agent and owner, including expired snapshots' do
    selected = save_snapshot(content: 'erasable evidence', expires_at: '2000-01-01', source_uri: 'fixture://source')
    save_snapshot(content: 'retained evidence', tags: tags + ['retained'])
    save_snapshot(content: 'another agent', tags: family + [other_agent, owner])
    save_snapshot(content: 'another owner', tags: family + [agent, other_owner])
    save_snapshot(content: 'barrier', tags: ['gaia_lifecycle', agent, owner])
    rows = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db)
    links = Legion::Data::Model::Local::Apollo::SourceLink.on(database: db)
    expect(rows.full_text(terms: 'erasable').select_map(:id)).to eq([selected[:id]])
    expect(links.select_map(:entry_id)).to eq([selected[:id]])
    seen = []

    result = described_class.delete_gaia_entries(tags: [agent, owner]) do |row|
      expect(row).to be_a(Hash)
      seen << row[:content]
      row[:id] == selected[:id]
    end

    expect(result).to eq(success: true, count: 1)
    expect(seen).to contain_exactly('erasable evidence', 'retained evidence')
    expect(links.count).to eq(0)
    expect(rows.full_text(terms: 'erasable').all).to be_empty
    index = Legion::Data::Model::Local::Apollo::KnowledgeFts.on(database: db)
    expect(index.where(Sequel.lit('content MATCH ?', 'erasable')).select_map(:rowid)).to be_empty
    expect(rows.select_map(:content)).to contain_exactly('retained evidence', 'another agent', 'another owner',
                                                         'barrier')
  end

  it 'refuses erasure without a predicate and an unambiguous agent and owner pair' do
    save_snapshot
    expect(described_class.delete_gaia_entries(tags: [agent, owner])).to include(success: false)
    [[], [agent], [owner], [agent, other_agent], [agent, owner, other_owner]].each do |selector|
      result = described_class.delete_gaia_entries(tags: selector) { raise 'unexpected predicate call' }
      expect(result).to eq(success: false, error: :private_gaia_state)
    end
    expect(described_class.gaia_entries(tags: tags)).to include(count: 1)
  end

  it 'rolls back the index and links on storage errors and propagates predicate mistakes' do
    entry = save_snapshot(content: 'retained snapshot', source_uri: 'fixture://source')
    expect do
      described_class.delete_gaia_entries(tags: [agent, owner]) { raise ArgumentError, 'broken predicate' }
    end.to raise_error(ArgumentError, 'broken predicate')
    rows = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db)
    links = Legion::Data::Model::Local::Apollo::SourceLink.on(database: db)
    allow(Legion::Data::Model::Local::Apollo::SourceLink).to receive(:on).and_raise(Sequel::Error, 'private failure')
    result = described_class.delete_gaia_entries(tags: [agent, owner]) { true }

    expect(result).to eq(success: false, error: :gaia_storage_unavailable)
    expect(rows.full_text(terms: 'retained').select_map(:id)).to eq([entry[:id]])
    expect(links.select_map(:entry_id)).to eq([entry[:id]])
  end

  it 'preserves old local/private tracker writes without making them available to a new agent' do
    expect(save_snapshot(tags: family + [owner])).to include(success: true)
    expect(described_class.gaia_entries(tags: family + [agent])).to include(success: true, results: [])
    expect(described_class.query(text: 'evidence')[:results]).to be_empty
  end

  it 'fails recovery when a matching barrier has a missing or ambiguous owner' do
    scope = ['gaia_lifecycle', agent]
    saved = save_snapshot(tags: scope + [owner])
    [[], ['i:broken'], [owner, other_owner]].each do |owners|
      entries = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db)
      entries.where(id: saved[:id]).update(tags: Legion::JSON.dump(scope + owners))
      expect(described_class.gaia_entries(tags: scope)).to eq(success: false, error: :gaia_storage_unavailable)
    end
  end

  it 'retains the supplied lifecycle expiry when replacing a snapshot' do
    barrier = ['gaia_lifecycle', agent, owner]
    save_snapshot(tags: barrier)
    expiry = '2000-01-01T00:00:00.000Z'
    expect(save_snapshot(tags: barrier, expires_at: expiry)).to include(success: true, mode: :updated)
    expect(described_class.gaia_entries(tags: barrier)[:results]).to contain_exactly(include(expires_at: expiry))
  end

  it 'does not publish the private text of storage failures or suppress programming errors' do
    original = Sequel::DatabaseError.new('synthetic private bytes')
    original.wrapped_exception = IOError.new('private driver details')
    original.set_backtrace(['/private/context/driver.rb:9:in synthetic_failure'])
    allow(Legion::Data::Model::Local::Apollo::KnowledgeFts).to receive(:on).and_raise(original)
    expect(described_class).to receive(:handle_exception) do |error, level:, operation:, **|
      expect(error).to be_a(Legion::Apollo::Helpers::GaiaState::PrivateError)
      expect(error.message).to include('Sequel::DatabaseError')
      expect(error.message).not_to include('synthetic private bytes')
      expect(error.backtrace).to contain_exactly(match(/\A\w+\.rb:\d+:/))
      expect(error.cause).to be_nil
      expect(error.instance_variables).to be_empty
      serialized = Marshal.dump(error)
      expect(serialized).not_to include('synthetic private bytes')
      expect(serialized).not_to include('private driver details')
      expect(serialized).not_to include('/private/context')
      expect(level).to eq(:warn)
      expect(operation).to eq(:apollo_local_write_entry)
    end
    expect(save_snapshot).to eq(success: false, error: :gaia_storage_unavailable)
    expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).count).to eq(0)

    allow(Legion::Data::Model::Local::Apollo::KnowledgeFts).to receive(:on).and_raise(NoMethodError,
                                                                                      'programming failure')
    expect { save_snapshot }.to raise_error(NoMethodError, 'programming failure')
    allow(Legion::Data::Model::Local::Apollo::KnowledgeFts).to receive(:on).and_raise(ArgumentError, 'invalid keyword')
    expect { save_snapshot }.to raise_error(ArgumentError, 'invalid keyword')
    expect { described_class.ingest(content: 'ordinary entry') }.to raise_error(ArgumentError, 'invalid keyword')
    expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).count).to eq(0)
  end

  it 'fails closed on damaged tags without logging the serialized record' do
    expect(Legion::Apollo::Helpers::GaiaState).to receive(:handle_exception) do |error, level:, operation:, **|
      expect(error.message).not_to include('synthetic private marker')
      expect(error.message).to include('Legion::JSON::ParseError')
      expect(error.cause).to be_nil
      expect(error.instance_variables).to be_empty
      expect(Marshal.dump(error)).not_to include('synthetic private marker')
      expect(error.backtrace).to contain_exactly(match(/\Agaia_state\.rb:\d+:/))
      expect(level).to eq(:warn)
      expect(operation).to eq(:apollo_invalid_visibility_tags)
    end
    expect(Legion::Apollo::Helpers::GaiaState.protected_row?(row: { tags: 'synthetic private marker' })).to be(true)
    expect(Legion::Apollo::Helpers::GaiaState.protected_row?(row: { tags: '{"malformed":true}' })).to be(true)
  end

  it 'keeps private recovery failures and their causes out of the async logging queue' do
    allow(Legion::Data::Model::Local::Apollo::Knowledge).to receive(:on) do
      Legion::JSON.load('synthetic corrupt barrier')
    end
    expect(described_class).to receive(:handle_exception) do |error, level:, operation:, **|
      expect(error.message).to include('Legion::JSON::ParseError')
      expect(error.cause).to be_nil
      expect(Marshal.dump(error)).not_to include('synthetic corrupt barrier')
      expect(error.backtrace).to contain_exactly(match(/\A\w+\.rb:\d+:/))
      expect(level).to eq(:warn)
      expect(operation).to eq(:apollo_gaia_entries)
    end
    expect(described_class.gaia_entries(tags: tags)).to eq(success: false, error: :gaia_storage_unavailable)
  end

  it 'propagates frozen-object errors from local, merged, direct and broker calls' do
    allow(described_class).to receive(:query).and_raise(FrozenError)
    allow(described_class).to receive(:ingest).and_raise(FrozenError)
    %i[local all].each do |scope|
      expect { Legion::Apollo.query(text: 'query', scope: scope) }.to raise_error(FrozenError)
      expect { Legion::Apollo.ingest(content: 'content', scope: scope) }.to raise_error(FrozenError)
    end

    stub_const('Legion::Extensions::Apollo::Runners::Knowledge', Module.new)
    allow(Legion::Apollo).to receive_messages(co_located_reader?: true, co_located_writer?: true)
    allow(Legion::Extensions::Apollo::Runners::Knowledge).to receive(:handle_query).and_raise(FrozenError)
    allow(Legion::Extensions::Apollo::Runners::Knowledge).to receive(:handle_ingest).and_raise(FrozenError)
    expect { Legion::Apollo.query(text: 'query') }.to raise_error(FrozenError)
    expect { Legion::Apollo.ingest(content: 'content') }.to raise_error(FrozenError)

    allow(Legion::Apollo).to receive_messages(co_located_reader?: false, co_located_writer?: false,
                                              transport_available?: true)
    allow(Legion::Apollo::Messages::Query).to receive(:new).and_raise(FrozenError)
    allow(Legion::Apollo::Messages::Ingest).to receive(:new).and_raise(FrozenError)
    expect { Legion::Apollo.query(text: 'query') }.to raise_error(FrozenError)
    expect { Legion::Apollo.ingest(content: 'content') }.to raise_error(FrozenError)
  end

  it 'never embeds a snapshot or tagged lookup and clears old embeddings on an update' do
    stub_const('Legion::LLM', Module.new)
    allow(Legion::LLM).to receive(:can_embed?).and_return(true)
    expect(Legion::LLM).not_to receive(:embed)
    result = save_snapshot
    expect(result).to include(success: true, mode: :inserted)
    entries = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db)
    entries.where(id: result[:id]).update(embedding: '[1,0]', embedded_at: '2025-01-01')
    expect(save_snapshot(content: 'changed evidence')).to include(success: true, mode: :updated)
    expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first).to include(embedding:   nil,
                                                                                            embedded_at: nil)
    expect(described_class.query(text: 'evidence', tags: tags)[:results]).to be_empty
    expect(described_class.query(text: 'evidence')[:results]).to be_empty
    expect(described_class.gaia_entries(tags: tags)[:results].first[:content]).to eq('changed evidence')
  end

  it 'keeps protected rows out of blank, FTS, fallback, projected, merged and all-tag retrieval before limiting' do
    4.times { |i| save_snapshot(content: "%% synthetic #{i}", tags: tags + ["t#{i}", 'public']) }
    ordinary = described_class.ingest(content: '%% synthetic general knowledge visible', tags: ['public'])
    ['', 'synthetic', '%%'].product([nil, 1, 2]).each do |text, principal|
      result = described_class.retrieve(text: text, requesting_principal_id: principal, limit: 1, tier: :l1)
      expect(result[:results].map { |entry| entry[:id] }).to eq([ordinary[:id]])
    end
    expect(described_class.query_by_tags(tags: [], limit: 1)[:results].first[:id]).to eq(ordinary[:id])
    expect(described_class.query_by_tags(tags: ['gaia'])[:results]).to be_empty
    expect(Legion::Apollo.query(text: 'synthetic', scope: :all)[:entries].map { |row| row[:id] }).to eq([ordinary[:id]])
    damaged = described_class.ingest(content: 'damaged row', tags: ['public'])
    entries = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db)
    entries.where(id: damaged[:id]).update(tags: '[')
    fallback = described_class.query_by_tags(tags: ['public'], limit: nil)
    expect(fallback[:results].map { |row| row[:id] }).to eq([ordinary[:id]])
  end

  it 'hides tracker sources and version chains and blocks public supersession of a tracker' do
    result = save_snapshot(source_uri: 'fixture://owner')
    expect(described_class.source_links_for(entry_id: result[:id])).to include(success: true, links: [])
    expect(described_class.version_chain(entry_id: result[:id])).to include(success: true, chain: [])
    expect(described_class.ingest(content: 'new', parent_knowledge_id: result[:id]))
      .to include(success: false, error: :private_gaia_state)
    expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first[:is_latest]).to be_truthy
  end

  it 'promotes only general global entries, including when legacy bond rows were labelled global' do
    save_snapshot
    %w[private team].each do |scope|
      described_class.ingest(content: "example #{scope}", tags: ['shared'], access_scope: scope)
    end
    described_class.ingest(content: 'legacy', tags: ['old'])
    entries = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db)
    entries.where(content: 'legacy').update(tags: '["bond","attachment"]')
    described_class.ingest(content: 'general', tags: ['shared'])
    expect(Legion::Apollo).to receive(:ingest).once.with(hash_including(content: 'general')).and_return(success: true)
    expect(described_class.promote_to_global(tags: [])).to eq(success: true, promoted: 1)
  end

  it 'never broadens a protected lookup or promotion when public tags are capped' do
    Legion::Settings[:apollo][:max_tags] = 1
    described_class.ingest(content: 'public research', tags: %w[bond finance])
    expect(Legion::Apollo).not_to receive(:ingest)
    expect(described_class.query_by_tags(tags: %w[bond calibration])).to include(success: true, results: [])
    expect(described_class.promote_to_global(tags: %w[bond attachment])).to eq(success: true, promoted: 0)
  end

  it 'keeps wrapped evidence out of ingestion, querying and publication' do
    evidence = { available: true, matches: [{ gaia_private: true, excerpt: 'synthetic excerpt' }] }
    expect(Legion::Apollo).not_to receive(:publish_ingest)
    expect(Legion::Apollo).not_to receive(:publish_query)
    expect(described_class).not_to receive(:generate_embedding)
    expect(Legion::Apollo.ingest(content: evidence)).to eq(success: false, error: :private_gaia_state)
    expect(Legion::Apollo.query(text: [evidence])).to include(success: true, entries: [])
    expect(described_class.ingest(content: 'synthetic', context: evidence)).to include(success: false)
    expect(described_class.write_entry(content: [evidence])).to include(success: false)
    expect(described_class.query(text: evidence)).to include(success: true, results: [])
    expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).count).to eq(0)
  end

  it 'rejects cyclic payloads without recursing indefinitely' do
    envelope = {}
    envelope[:context] = envelope
    expect(Legion::Apollo.ingest(content: 'synthetic', metadata: envelope))
      .to eq(success: false, error: :private_gaia_state)
  end

  it 'does not accept reserved records from untrusted publishers, even after the normal tag cap' do
    allow(Legion::Apollo).to receive_messages(co_located_writer?: true, transport_available?: true)
    expect(Legion::Apollo).not_to receive(:publish_ingest)
    expect(Legion::Apollo).not_to receive(:direct_ingest)
    variants = [%w[self-knowledge behavior], %w[self_knowledge bond], %w[gaia response-attribution],
                %w[bond calibration weights], %w[bond communication_pattern], %w[partner preference],
                %w[theory_of_mind agent_model], %w[trust trust_entry], %w[social_graph reputation],
                %w[partner:person], %w[owner:person], %w[partner_interaction], ['GAIA-Lifecycle'],
                %w[gaia_calibration], ["#{agent}truncated"], Array.new(21) { |index| "t#{index}" } + [owner]]
    variants.each do |private_tags|
      %i[local global all].each do |scope|
        result = Legion::Apollo.ingest(content: 'untrusted', tags: private_tags, scope: scope, source_channel: 'gaia')
        expect(result).to eq(success: false, error: :private_gaia_state)
      end
    end
    expect(described_class.write_entry(content: 'untrusted', tags: tags)).to include(success: false)
    expect(described_class.ingest(content: 'untrusted', gaia_private: true)).to include(success: false)
    expect(described_class.ingest(content: 'untrusted', metadata: { 'tags' => family })).to include(success: false)
    expect(Legion::Apollo.ingest(content: 'untrusted', context: { 'gaia_private' => true })).to include(success: false)
    expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).count).to eq(0)
  end
end
