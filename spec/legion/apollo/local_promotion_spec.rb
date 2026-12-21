# frozen_string_literal: true

require 'sequel'
require 'sequel/extensions/migration'

RSpec.describe Legion::Apollo::Local do
  describe '.query_by_tags' do
    context 'when not started' do
      before { allow(described_class).to receive(:started?).and_return(false) }

      it 'returns error' do
        result = described_class.query_by_tags(tags: %w[sensor calibration])
        expect(result[:success]).to be false
        expect(result[:error]).to eq(:not_started)
      end
    end

    context 'when started' do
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

        now = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
        expires_at = (Time.now.utc + 3600).strftime('%Y-%m-%dT%H:%M:%S.%LZ')

        Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).insert(
          content:      'unrelated first row',
          content_hash: 'hash-unrelated',
          tags:         '["other"]',
          confidence:   0.3,
          expires_at:   expires_at,
          created_at:   now,
          updated_at:   now
        )
        Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).insert(
          content:      'matching row one',
          content_hash: 'hash-match-1',
          tags:         '["sensor","calibration","weights"]',
          confidence:   0.8,
          expires_at:   expires_at,
          created_at:   now,
          updated_at:   now
        )
        Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).insert(
          content:      'matching row two',
          content_hash: 'hash-match-2',
          tags:         '["sensor","calibration","second"]',
          confidence:   0.7,
          expires_at:   expires_at,
          created_at:   now,
          updated_at:   now
        )
      end

      after do
        described_class.shutdown
        db.disconnect
      end

      it 'filters by tag intersection' do
        result = described_class.query_by_tags(tags: %w[sensor calibration])
        expect(result[:success]).to be true
        expect(result[:results].size).to eq(2)
      end

      it 'excludes entries missing requested tags' do
        result = described_class.query_by_tags(tags: %w[sensor calibration nonexistent])
        expect(result[:success]).to be true
        expect(result[:results]).to be_empty
      end

      it 'applies limit after filtering matching tags' do
        result = described_class.query_by_tags(tags: %w[sensor calibration], limit: 1)

        expect(result[:success]).to be true
        expect(result[:results].size).to eq(1)
        parsed_tags = Legion::JSON.load(result[:results].first[:tags])
        expect(parsed_tags).to include('sensor', 'calibration')
      end

      it 'uses the configured limit unless the caller supplies a limit or explicitly requests all matches' do
        Legion::Settings[:apollo][:local][:tag_query_limit] = 1
        tags = %w[sensor calibration]
        expect(described_class.query_by_tags(tags: tags)[:count]).to eq(1)
        expect(described_class.query_by_tags(tags: tags, limit: 2)[:count]).to eq(2)
        expect(described_class.query_by_tags(tags: tags, limit: 0)[:count]).to eq(0)
        expect(described_class.query_by_tags(tags: tags, limit: nil)[:count]).to eq(2)
      end

      it 'does not treat a missing configured limit as a request for every matching row' do
        Legion::Settings[:apollo][:local][:tag_query_limit] = nil
        expect { described_class.query_by_tags(tags: %w[sensor]) }
          .to raise_error(ArgumentError, 'invalid apollo.local.tag_query_limit')
      end

      it 'falls back to Ruby filtering for SQL compatibility errors while the DB is usable' do
        allow(described_class).to receive(:query_by_tags_via_ruby).and_call_original
        # SQLite's json_each raises on malformed JSON. Exercise the actual
        # compatibility path and prove it excludes damaged rows.
        Legion::Data::Model::Local::Apollo::Knowledge.on(database: db)
                                                     .where(content: 'unrelated first row').update(tags: '[')

        result = described_class.query_by_tags(tags: %w[sensor calibration])

        expect(result[:success]).to be true
        expect(result[:results].map { |row| row[:content] }).to contain_exactly('matching row one', 'matching row two')
        expect(described_class).to have_received(:query_by_tags_via_ruby).with(
          connection: db,
          tags:       %w[sensor calibration],
          limit:      50
        )
      end
    end

    context 'when the local DB is unavailable' do
      before do
        stub_const('Legion::Data::Local', Module.new do
          extend self

          define_method(:connected?) { true }
          define_method(:connection) { nil }
        end)
        allow(described_class).to receive(:started?).and_return(true)
      end

      it 'returns not_started without querying SQL or Ruby fallback' do
        expect(described_class).not_to receive(:query_by_tags_via_sql)
        expect(described_class).not_to receive(:query_by_tags_via_ruby)

        result = described_class.query_by_tags(tags: %w[sensor calibration])

        expect(result[:success]).to be false
        expect(result[:error]).to eq(:not_started)
      end
    end

    context 'when started changes before the query uses the DB' do
      let(:db) { Sequel.sqlite }

      before do
        local_db = db
        stub_const('Legion::Data::Local', Module.new do
          extend self

          define_method(:connected?) { true }
          define_method(:connection) { local_db }
        end)
        allow(described_class).to receive(:started?).and_return(true, false)
      end

      it 'returns not_started before SQL or Ruby fallback reads local_knowledge' do
        expect(described_class).not_to receive(:query_by_tags_via_sql)
        expect(described_class).not_to receive(:query_by_tags_via_ruby)

        result = described_class.query_by_tags(tags: %w[sensor calibration])

        expect(result[:success]).to be false
        expect(result[:error]).to eq(:not_started)
      end
    end

    context 'when the DB becomes unavailable after SQL raises' do
      let(:db) { Sequel.sqlite }

      before do
        allow(Legion::Data::Local).to receive_messages(connected?: true, connection: db, register_migrations: nil)
        Sequel::Migrator.run(db, Legion::Apollo::Local::MIGRATION_PATH)
        described_class.start
        allow(described_class).to receive(:started?).and_return(true, true, false)
        allow(Legion::Data::Model::Local::Apollo::Knowledge).to receive(:on)
          .and_raise(Sequel::DatabaseConnectionError, 'closed')
      end

      after do
        described_class.shutdown
        db.disconnect
      end

      it 'does not fall back to Ruby filtering' do
        expect(described_class).not_to receive(:query_by_tags_via_ruby)

        result = described_class.query_by_tags(tags: %w[sensor calibration])

        expect(result[:success]).to be false
        expect(result[:error]).to eq('closed')
      end
    end
  end

  describe '.promote_to_global' do
    context 'when not started' do
      before { allow(described_class).to receive(:started?).and_return(false) }

      it 'returns error' do
        result = described_class.promote_to_global(tags: %w[sensor])
        expect(result[:success]).to be false
        expect(result[:error]).to eq(:not_started)
      end
    end

    context 'when started with entries' do
      before do
        allow(described_class).to receive(:started?).and_return(true)
        allow(described_class).to receive(:local_db_connection).and_return(double('local_db'))
        allow(described_class).to receive(:local_db_usable?).and_return(true)
        allow(described_class).to receive(:query_by_tags).and_return({
                                                                       success: true,
                                                                       results: [
                                                                         {
                                                                           content:      'test data',
                                                                           access_scope: 'global',
                                                                           tags:         '["sensor","reading"]',
                                                                           confidence:   0.8,
                                                                           raw_content:  'raw test data',
                                                                           valid_from:   '2026-04-01T00:00:00.000Z',
                                                                           valid_to:     '2026-04-30T23:59:59.000Z'
                                                                         }
                                                                       ]
                                                                     })
        allow(Legion::Apollo).to receive(:ingest).and_return({ success: true })
      end

      it 'promotes entries above confidence threshold' do
        result = described_class.promote_to_global(tags: %w[sensor reading], min_confidence: 0.6)
        expect(result[:success]).to be true
        expect(result[:promoted]).to eq(1)
      end

      it 'respects the promotion threshold and a caller-supplied override independently of query confidence' do
        Legion::Settings[:apollo][:local][:promotion_min_confidence] = 0.9
        expect(described_class.promote_to_global(tags: %w[sensor reading])[:promoted]).to eq(0)
        expect(described_class.promote_to_global(tags: %w[sensor reading], min_confidence: 0.8)[:promoted]).to eq(1)
        expect(Legion::Apollo).to have_received(:ingest).once
      end

      it 'skips entries below confidence threshold' do
        weak = { content: 'low', tags: '["sensor"]', access_scope: 'global', confidence: 0.3 }
        allow(described_class).to receive(:query_by_tags).and_return(success: true, results: [weak])
        result = described_class.promote_to_global(tags: %w[sensor], min_confidence: 0.6)
        expect(result[:promoted]).to eq(0)
      end

      it 'adds promoted_from_local tag' do
        expect(Legion::Apollo).to receive(:ingest).with(hash_including(
                                                          tags:           array_including('promoted_from_local'),
                                                          source_channel: 'local_promotion',
                                                          scope:          :global
                                                        ))
        described_class.promote_to_global(tags: %w[sensor reading])
      end

      it 'preserves raw content and temporal windows when promoting' do
        expect(Legion::Apollo).to receive(:ingest).with(hash_including(
                                                          raw_content: 'raw test data',
                                                          valid_from:  '2026-04-01T00:00:00.000Z',
                                                          valid_to:    '2026-04-30T23:59:59.000Z'
                                                        ))

        described_class.promote_to_global(tags: %w[sensor reading])
      end
    end

    context 'when query_by_tags detects shutdown during promotion' do
      before do
        allow(described_class).to receive(:local_db_connection).and_return(double('local_db'))
        allow(described_class).to receive(:local_db_usable?).and_return(true)
        allow(described_class).to receive(:query_by_tags).and_return({ success: false, error: :not_started })
      end

      it 'propagates the availability failure instead of reporting zero promoted' do
        result = described_class.promote_to_global(tags: %w[sensor])

        expect(result[:success]).to be false
        expect(result[:error]).to eq(:not_started)
      end
    end
  end
end
