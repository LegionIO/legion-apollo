# frozen_string_literal: true

require 'spec_helper'
require 'sequel'
require 'sequel/extensions/migration'

RSpec.describe Legion::Apollo::Local do
  before do
    described_class.shutdown if described_class.started?
  end

  describe '.start / .shutdown / .started?' do
    it 'is not started by default' do
      expect(described_class.started?).to be false
    end

    context 'when Data::Local is available' do
      let(:db) { Sequel.sqlite }

      before do
        allow(Legion::Data::Local).to receive_messages(connected?: true, connection: db)
        allow(Legion::Data::Local).to receive(:register_migrations) do |name:, path:|
          Sequel::Migrator.run(db, path, table: :"schema_migrations_#{name}")
        end
      end

      after { db.disconnect }

      it 'starts and registers migrations' do
        described_class.start
        expect(described_class.started?).to be true
        expect(Legion::Data::Local).to have_received(:register_migrations).with(
          name: :apollo_local, path: anything
        )
      end

      it 'merges standalone defaults without replacing an explicit limit' do
        Legion::Settings.reset!
        Legion::Settings.load
        Legion::Settings.merge_settings(:apollo, { local: { default_limit: 2 } })
        described_class.start

        expect(described_class.started?).to be(true)
        expect(Legion::Settings[:apollo][:local]).to include(default_limit: 2, retention_years: 5)
      end

      it 'merges partial nested settings while preserving explicit false and zero values' do
        Legion::Settings.reset!
        local = { include_inferences: false, graph: { entity_limit: 0 } }
        Legion::Settings.merge_settings(:apollo, { local: local, confidence: { write_gate: 0 } })
        described_class.start
        expect(Legion::Settings[:apollo][:local][:graph]).to include(default_depth: 3, entity_limit: 0)
        expect(Legion::Settings[:apollo][:confidence]).to include(write_gate: 0, high: 0.8)
        described_class.ingest(content: 'Assumption', is_inference: true)
        expect(described_class.query(text: 'Assumption')[:results]).to be_empty
        expect(described_class.query(text: 'Assumption', include_inferences: true)[:count]).to eq(1)
      end

      it 'shuts down cleanly' do
        described_class.start
        described_class.shutdown
        expect(described_class.started?).to be false
      end

      it 'isolates queries and writes when Data replaces the local connection' do
        described_class.start
        expect(described_class.ingest(content: 'first store')).to include(success: true)
        second = Sequel.sqlite
        allow(Legion::Data::Local).to receive(:connection).and_return(second)
        allow(Legion::Data::Local).to receive(:register_migrations) do |name:, path:|
          Sequel::Migrator.run(second, path, table: :"schema_migrations_#{name}")
        end
        expect(described_class.started?).to be(false)
        described_class.start
        expect(described_class.query(text: 'first')).to include(results: [])
        expect(described_class.ingest(content: 'second store')).to include(success: true)
        expect(described_class.query(text: 'second')[:results]).to contain_exactly(include(content: 'second store'))
        original = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db)
        expect(original.select_map(:content)).to eq(['first store'])
      ensure
        second&.disconnect
      end

      it 'propagates registration mistakes through both startup layers and leaves the client stopped' do
        [ArgumentError, NoMethodError, FrozenError].each do |type|
          allow(Legion::Data::Local).to receive(:register_migrations).and_raise(type, 'invalid migration')
          expect { Legion::Apollo.start }.to raise_error(type, 'invalid migration')
          expect(described_class.started?).to be(false)
          expect(Legion::Apollo.started?).to be(false)
          expect(Legion::Apollo.data_available?).to be(false)
        end
      end

      it 'propagates an argument error wrapped by the SQLite adapter' do
        error = Sequel::DatabaseError.new('migration failed')
        error.wrapped_exception = ArgumentError.new('invalid migration')
        allow(Legion::Data::Local).to receive(:register_migrations).and_raise(error)
        expect { Legion::Apollo.start }.to raise_error(Sequel::DatabaseError) do |failure|
          expect(failure.wrapped_exception).to be_a(ArgumentError)
        end
        expect(described_class.started?).to be(false)
        expect(Legion::Apollo.started?).to be(false)
      end

      it 'keeps the global client available when local migration storage is offline' do
        allow(Legion::Data::Local).to receive(:register_migrations).and_raise(IOError, 'private location')
        expect(described_class).to receive(:handle_exception) do |error, level:, operation:, **|
          expect(level).to eq(:error)
          expect(operation).to eq('apollo.local.start')
          expect(Marshal.dump(error)).not_to include('private location')
        end
        Legion::Apollo.start
        expect(Legion::Apollo.started?).to be(true)
        expect(described_class.started?).to be(false)
      end

      it 'handles runtime startup failures and permits a subsequent clean start' do
        allow(described_class).to receive(:start).and_raise(RuntimeError, 'local service unavailable')
        expect(Legion::Apollo).to receive(:handle_exception).with(
          instance_of(Legion::Apollo::Helpers::GaiaState::PrivateError), level: :error, operation: 'apollo.start'
        ).and_return(true)
        expect(Legion::Apollo.start).to be_falsey
        expect(Legion::Apollo.started?).to be(false)
        allow(described_class).to receive(:start).and_call_original
        Legion::Apollo.start
        expect(Legion::Apollo.started?).to be(true)
      end

      it 'clears readiness on shutdown and propagates a frozen-object error' do
        Legion::Apollo.start
        allow(described_class).to receive(:shutdown).and_raise(FrozenError, 'frozen client')
        expect { Legion::Apollo.shutdown }.to raise_error(FrozenError, 'frozen client')
        expect(Legion::Apollo.started?).to be(false)
      ensure
        described_class.reset!
      end

      it 'reports shutdown I/O failures and still clears readiness' do
        Legion::Apollo.start
        allow(described_class).to receive(:shutdown).and_raise(IOError, 'storage offline')
        expect(Legion::Apollo).to receive(:handle_exception).with(
          instance_of(Legion::Apollo::Helpers::GaiaState::PrivateError), level: :warn, operation: 'apollo.shutdown'
        )
        Legion::Apollo.shutdown
        expect(Legion::Apollo.started?).to be(false)
      ensure
        described_class.reset!
      end
    end

    context 'when Data::Local is not available' do
      it 'does not start' do
        described_class.start
        expect(described_class.started?).to be false
      end
    end

    context 'when disabled in settings' do
      before do
        Legion::Settings.loader.settings[:apollo] = Legion::Apollo::Settings.default.merge(local: { enabled: false })
      end

      it 'does not start' do
        described_class.start
        expect(described_class.started?).to be false
      end
    end
  end

  describe '#upsert' do
    let(:db) { Sequel.sqlite }

    before do
      local_db = db
      stub_const('Legion::Data::Local', Module.new do
        extend self

        define_method(:connected?) { true }
        define_method(:connection) { local_db }
        define_method(:register_migrations) { |**_| nil }
      end)
      Sequel::Migrator.run(local_db, Legion::Apollo::Local::MIGRATION_PATH)
      described_class.start
    end

    after { described_class.reset! }

    it 'accepts a host that loads the optional LLM namespace without its embedding provider' do
      stub_const('Legion::LLM', Module.new)
      expect(described_class.ingest(content: 'provider optional')).to include(success: true)
      expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first).to include(embedding:   nil,
                                                                                              embedded_at: nil)
    end

    it 'never writes to another database when the active store changes during embedding' do
      replacement = Sequel.sqlite
      Sequel::Migrator.run(replacement, Legion::Apollo::Local::MIGRATION_PATH)
      stub_const('Legion::LLM', Module.new)
      allow(Legion::LLM).to receive(:can_embed?).and_return(true)
      allow(Legion::LLM).to receive(:embed) do
        allow(Legion::Data::Local).to receive(:connection).and_return(replacement)
        described_class.start
        { vector: [1.0] }
      end
      %i[ingest write_entry].each do |method|
        allow(Legion::Data::Local).to receive(:connection).and_return(db)
        described_class.start
        result = described_class.public_send(method, content: 'originating store')
        expect(result).to eq(success: false, error: :not_started)
      end
      expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: replacement).count).to eq(0)
      expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).count).to eq(0)
    ensure
      replacement&.disconnect
    end

    it 'retains unembedded writes and text matches on operational provider failures' do
      stub_const('Legion::LLM', Module.new)
      stub_const('Legion::LLM::LLMError', Class.new(StandardError))
      allow(Legion::LLM).to receive(:can_embed?).and_return(true)
      expect(described_class).to receive(:handle_exception).exactly(6).times do |error, level:, operation:, **|
        expect(level).to eq(:warn)
        expect(operation).to eq('apollo.local.generate_embedding')
        expect(Marshal.dump(error)).not_to include('private provider details')
      end
      [IOError, RuntimeError, Legion::LLM::LLMError].each_with_index do |type, index|
        allow(Legion::LLM).to receive(:embed).and_raise(type, 'private provider details')
        text = "evidence#{index}"
        result = described_class.ingest(content: text)
        expect(result).to include(success: true)
        expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).where(id: result[:id]).first).to include(
          embedding: nil, embedded_at: nil
        )
        expect(described_class.query(text: text)[:results]).to contain_exactly(include(id: result[:id]))
      end
    end

    it 'does not silently drop embedding and reranking contract errors' do
      described_class.ingest(content: 'existing evidence')
      stub_const('Legion::LLM', Module.new)
      allow(Legion::LLM).to receive(:can_embed?).and_return(true)
      [ArgumentError, NoMethodError, TypeError, FrozenError].each do |type|
        allow(Legion::LLM).to receive(:embed).and_raise(type, 'provider contract')
        expect { described_class.ingest(content: 'fixture') }.to raise_error(type, 'provider contract')
        expect { described_class.query(text: 'existing') }.to raise_error(type, 'provider contract')
      end
      expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).count).to eq(1)
    end

    it 'inserts a new entry when no matching tags exist' do
      result = described_class.upsert(
        content:        'initial state',
        tags:           %w[service_graph health agent-123],
        source_channel: 'gaia',
        confidence:     0.9
      )
      expect(result[:success]).to be true
      expect(result[:mode]).to eq(:inserted)
    end

    it 'updates existing entry when matching tags found' do
      described_class.upsert(
        content:        'initial state',
        tags:           %w[service_graph health agent-123],
        source_channel: 'gaia'
      )
      result = described_class.upsert(
        content:        'updated state',
        tags:           %w[service_graph health agent-123],
        source_channel: 'gaia'
      )
      expect(result[:success]).to be true
      expect(result[:mode]).to eq(:updated)

      query_result = described_class.query(text: 'updated state', tags: %w[service_graph health agent-123])
      expect(query_result[:results].size).to eq(1)
      expect(query_result[:results].first[:content]).to eq('updated state')
    end

    it 'matches tags exactly — different tags create new entry' do
      described_class.upsert(content: 'A', tags: %w[service_graph health agent-123])
      described_class.upsert(content: 'B', tags: %w[service_graph health agent-456])

      result_a = described_class.query(text: '', tags: %w[agent-123])
      result_b = described_class.query(text: '', tags: %w[agent-456])
      expect(result_a[:results].size).to eq(1)
      expect(result_a[:results].first[:content]).to eq('A')
      expect(result_b[:results].size).to eq(1)
      expect(result_b[:results].first[:content]).to eq('B')
    end

    it 'returns not_started when store is not running' do
      described_class.reset!
      result = described_class.upsert(content: 'x', tags: ['a'])
      expect(result[:success]).to be false
    end

    it 'handles tag order normalization' do
      described_class.upsert(content: 'first', tags: %w[b a c])
      result = described_class.upsert(content: 'second', tags: %w[c a b])
      expect(result[:mode]).to eq(:updated)
    end

    it 'normalizes tags before matching an upserted row' do
      described_class.upsert(content: 'first', tags: ['Team Bond', 'Extra!'])
      result = described_class.upsert(content: 'second', tags: %w[team_bond extra_])

      expect(result[:mode]).to eq(:updated)
      expect(Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).count).to eq(1)
    end

    it 'refreshes expires_at and embedding metadata when updating an expired row' do
      tags = %w[service_graph health agent-123]
      create_result = described_class.upsert(content: 'initial state', tags: tags, source_channel: 'gaia')
      row_id = create_result[:id]
      expired_at = (Time.now.utc - 3600).strftime('%Y-%m-%dT%H:%M:%S.%LZ')
      entries = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db)
      entries.where(id: row_id).update(expires_at: expired_at, embedding: nil, embedded_at: nil)

      stub_const('Legion::LLM', Module.new do
        extend self

        define_method(:can_embed?) { true }
        define_method(:embed) { |_text, **_| { vector: Array.new(8, 0.25), model: 'test' } }
      end)

      result = described_class.upsert(content: 'refreshed state', tags: tags, source_channel: 'gaia')
      expect(result).to include(success: true, mode: :updated, id: row_id)

      row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).where(id: row_id).first
      expect(Time.parse(row[:expires_at])).to be > Time.now.utc
      expect(row[:embedding]).not_to be_nil
      expect(row[:embedded_at]).not_to be_nil

      query_result = described_class.query(text: 'refreshed state', tags: tags)
      expect(query_result[:success]).to be true
      expect(query_result[:results].map { |entry| entry[:id] }).to include(row_id)
    end

    it 'updates explicit raw source and temporal windows together with indexed content' do
      described_class.upsert(content: 'Old policy', tags: ['policy'], raw_content: 'Old source',
                             valid_from: '2026-01-01', valid_to: '2026-03-31')

      described_class.upsert(content: 'New policy', tags: ['policy'], raw_content: 'New verbatim source',
                             valid_from: '2026-04-01', valid_to: '2026-06-30')
      current = described_class.query(text: 'New policy', as_of: '2026-05-01')
      historical = described_class.query(text: 'New policy', as_of: '2026-02-01')

      expect(current[:results].map { |row| row[:raw_content] }).to eq(['New verbatim source'])
      expect(historical[:results]).to be_empty
      expect(described_class.query(text: 'Old policy')[:results]).to be_empty
    end

    it 'refreshes raw content that was derived from the previous indexed content' do
      described_class.upsert(content: 'Old summary', tags: ['summary'])

      described_class.upsert(content: 'New summary', tags: ['summary'])

      expect(described_class.query(text: 'New summary')[:results].first[:raw_content]).to eq('New summary')
    end

    it 'preserves explicit source and omitted validity but allows clearing validity explicitly' do
      described_class.upsert(content: 'Summary', tags: ['source'], raw_content: 'Verbatim document',
                             valid_from: '2026-04-01', valid_to: '2026-06-30')
      described_class.upsert(content: 'Revised summary', tags: ['source'])

      expect(described_class.query(text: 'Revised summary', as_of: '2026-02-01')[:results]).to be_empty
      current = described_class.query(text: 'Revised summary', as_of: '2026-05-01')
      expect(current[:results].first[:raw_content]).to eq('Verbatim document')

      described_class.upsert(content: 'Revised summary', tags: ['source'], valid_from: nil, valid_to: nil)
      unrestricted = described_class.query(text: 'Revised summary', as_of: '2026-02-01')
      expect(unrestricted[:results].map { |row| row[:raw_content] }).to eq(['Verbatim document'])
    end

    it 'rolls back the base row update when FTS rebuild fails' do
      tags = %w[service_graph health agent-123]
      create_result = described_class.upsert(content: 'initial state', tags: tags, source_channel: 'gaia')
      row_id = create_result[:id]

      allow(Legion::Data::Model::Local::Apollo::KnowledgeFts).to receive(:on).and_raise(Sequel::DatabaseError,
                                                                                        'fts rebuild failure')

      result = described_class.upsert(content: 'updated state', tags: tags, source_channel: 'gaia')

      expect(result[:success]).to be false
      expect(result[:error]).to eq('fts rebuild failure')

      row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).where(id: row_id).first
      expect(row[:content]).to eq('initial state')

      query_result = described_class.query(text: 'initial state', tags: tags)
      expect(query_result[:success]).to be true
      expect(query_result[:results].map { |entry| entry[:id] }).to include(row_id)
    end
  end
end
