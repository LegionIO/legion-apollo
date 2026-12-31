# frozen_string_literal: true

require 'spec_helper'
require 'sequel'
require 'sequel/extensions/migration'
require 'tmpdir'

RSpec.describe 'Apollo local bounded history and conditional publications' do
  let(:directory) { Dir.mktmpdir('apollo-publication-') }
  let(:path) { File.join(directory, 'knowledge.sqlite') }
  let(:db) { Sequel.sqlite(path) }
  let(:knowledge) { Legion::Data::Model::Local::Apollo::Knowledge.on(database: db) }
  let(:receipts) { Legion::Data::Model::Local::Apollo::PublicationReceipt.on(database: db) }
  let(:source) { 'technical-observer' }
  let(:scope_digest) { 'a' * 64 }
  let(:runner) { 'Legion::Extensions::Example::Runners::Work' }
  let(:filters) do
    { tags: [], limit: 2, source_agent: source, source_channel: 'task_outcome', order: :id_desc,
      scope: { access_scope: 'private', latest: true, inferences: false, owner: :none } }
  end
  let(:options) { { scope: :local, access_scope: 'private', source_agent: source, source_channel: 'task_outcome' } }

  before do
    Legion::Apollo::Local.shutdown
    Sequel::TimestampMigrator.new(db, Legion::Apollo::Local::MIGRATION_PATH, table: :schema_migrations_apollo_local).run
    allow(Legion::Data::Local).to receive_messages(connected?: true, connection: db, register_migrations: nil)
    Legion::Apollo::Local.start
  end

  after do
    Legion::Apollo::Local.shutdown
    db.disconnect
    FileUtils.remove_entry(directory)
  end

  def event(number:, predecessor: nil, outcome: 'success', **changes)
    reference = { task_id: number, attempt_id: "attempt-#{number}", scope_sha256: scope_digest }
    publication = { event_id: Digest::SHA256.hexdigest("event-#{number}"), task_reference: reference, predecessor_event_id: predecessor }
    record = { event_id: publication[:event_id], task_reference: reference, situation: "#{runner}#perform",
               source_agent: source, evidence: 'technical_execution', outcome: outcome,
               lesson: 'Synthetic technical observation' }.merge(changes)
    { content: Legion::JSON.dump(record), publication: publication, **options }
  end

  def predecessor(event_id:)
    target = { runner_class: runner, function: 'perform', scope_sha256: scope_digest, event_id: event_id }
    Legion::Apollo::Local.query_by_tags(**filters, limit: 1, publication_target: target)
  end

  def seed(id:, content: '{}', **changes)
    now = Time.now.utc.iso8601(3)
    knowledge.insert({ id: id, content: content, content_hash: "fixture-#{id}", raw_content: content, tags: '[]',
                       source_agent: source, source_channel: 'task_outcome', access_scope: 'private',
                       is_latest: true, is_inference: false, expires_at: (Time.now.utc + 3600).iso8601(3),
                       created_at: now, updated_at: now }.merge(changes))
  end

  it 'selects original newest rows and independently excludes every scoped predicate' do
    seed(id: 1)
    [{ source_agent: 'other' }, { source_channel: 'other' }, { identity_principal_id: 4 }, { identity_id: 5 },
     { identity_canonical_name: 'owner' }, { is_inference: true }, { is_latest: false }, { access_scope: 'global' },
     { expires_at: Time.now.utc.iso8601(3) }].each_with_index { |fields, index| seed(id: index + 2, **fields) }
    result = Legion::Apollo::Local.query_by_tags(**filters)
    expect(result).to include(success: true, complete: true, count: 1)
    expect(result[:results]).to eq(knowledge.where(id: 1).all)
  end

  it 'bounds before exclusions, retains malformed content and preserves SQL/Ruby fallback parity' do
    (10..15).each { |id| seed(id: id, content: Legion::JSON.dump({ situation: "#{runner}#work_#{id}" })) }
    excluded = (13..15).map { |id| "#{runner}#work_#{id}" }
    args = filters.merge(scan_limit: 4, exclude_situations: excluded)
    expect(Legion::Apollo::Local.query_by_tags(**args)[:results].map { |row| row[:id] }).to eq([12])
    knowledge.where(id: 14).update(content: 'not JSON')
    expected = Legion::Apollo::Local.query_by_tags(**args)
    expect(expected[:results].map { |row| row[:id] }).to eq([14, 12])
    allow(Legion::Data::Model::Local::Apollo::Knowledge).to receive(:on).and_wrap_original do |original, **keywords|
      original.call(**keywords).with_extend do
        def matching_tags(**)
          raise Sequel::DatabaseError, 'JSON SQL unavailable'
        end
      end
    end
    expect(Legion::Apollo::Local.query_by_tags(**args)).to eq(expected)
  end

  it 'refuses protected evidence and distinguishes unavailable, changed and failed sources' do
    seed(id: 1)
    seed(id: 2)
    allow(Legion::Apollo::Helpers::GaiaState).to receive(:protected_row?).and_call_original
    allow(Legion::Apollo::Helpers::GaiaState).to receive(:protected_row?)
      .with(row: hash_including(id: 2)).and_return(true)
    expect(Legion::Apollo::Local.query_by_tags(**filters,
limit: 1)).to include(error: :protected_history, results: [], complete: false)
    allow(Legion::Apollo::Helpers::GaiaState).to receive(:protected_row?).and_return(false)
    original_connection = db
    change_source = -> { allow(Legion::Data::Local).to receive(:connection).and_return(Sequel.sqlite) }
    allow(Legion::Data::Model::Local::Apollo::Knowledge).to receive(:on).and_wrap_original do |original, **keywords|
      original.call(**keywords).with_extend do
        define_method(:history_rows) { |**filters| super(**filters).tap { change_source.call } }
      end
    end
    expect(Legion::Apollo::Local.query_by_tags(**filters)).to include(error: :source_changed, complete: false)
    allow(Legion::Data::Local).to receive(:connection).and_return(original_connection)
    allow(Legion::Data::Model::Local::Apollo::Knowledge).to receive(:on).and_raise(Sequel::DatabaseError, 'unavailable')
    expect(Legion::Apollo::Local.query_by_tags(**filters)).to include(error: :storage_error, results: [],
                                                                      complete: false)
    Legion::Apollo::Local.shutdown
    expect(Legion::Apollo::Local.query_by_tags(**filters)).to include(error: :not_started, complete: false)
  end

  it 'rejects malformed explicit restrictions instead of silently broadening the read' do
    [{ scope: {} }, { scope: false }, { publication_target: false }, { source_agent: 'é' },
     { source_channel: '' }, { exclude_situations: nil }, { limit: nil }, { limit: 0 }, { limit: 1001 },
     { order: :created_at }, { scan_limit: 4 }, { exclude_situations: ['bad'] },
     { exclude_situations: ["#{runner}#perform"], scan_limit: 1 }].each do |change|
      expect { Legion::Apollo::Local.query_by_tags(**filters, **change) }.to raise_error(ArgumentError)
    end
    expect(Legion::Apollo::Local.query_by_tags(**filters)).to include(success: true, complete: true, count: 0)
  end

  it 'accepts one original task attempt and freezes the loser across delayed replay in either outcome order' do
    %w[success failure].each_with_index do |outcome, index|
      release = nil
      writer = nil
      initial = event(number: (index * 3) + 1)
      expect(Legion::Apollo::Local.ingest(**initial)).to include(publication_status: :accepted)
      prior = initial[:publication][:event_id]
      first = event(number: (index * 3) + 2, predecessor: prior, outcome: outcome)
      delayed = event(number: (index * 3) + 3, predecessor: prior,
                      outcome: outcome == 'success' ? 'failure' : 'success')
      entered = Queue.new
      release = Queue.new
      writer = Thread.new do
        entered << true
        release.pop
        Legion::Apollo::Local.ingest(**delayed)
      end
      expect(entered.pop(timeout: 5)).to be true
      expect(Legion::Apollo::Local.ingest(**first)).to include(publication_status: :accepted)
      release << true
      expect(writer.value).to include(success: false, error: :publication_predecessor_mismatch,
                                      publication_status: :unresolved)
      expect(Legion::Apollo::Local.ingest(**delayed)).to include(error: :publication_predecessor_mismatch)
      changed_predecessor = delayed[:publication].merge(predecessor_event_id: first[:publication][:event_id])
      frozen = delayed.merge(publication: changed_predecessor)
      expect(Legion::Apollo::Local.ingest(**frozen)).to include(error: :conflicting_publication)
      expect(predecessor(event_id: delayed[:publication][:event_id])[:publication_receipt]).to include(state: 'pending')
      # A separate real scope keeps the reverse-order case independent.
      allow(self).to receive(:scope_digest).and_return('b' * 64)
    ensure
      release&.push(true)
      writer&.join
    end
    expect(knowledge.count).to eq(4)
    expect(receipts.where(state: 'pending').count).to eq(2)
  end

  it 'persists the validated input snapshot when a caller mutates its original arguments while waiting' do
    release = nil
    writer = nil
    args = event(number: 1)
    original_content = args[:content].dup
    entered = Queue.new
    release = Queue.new
    allow(Legion::Apollo::Local::PublicationEvent).to receive(:new).and_wrap_original do |original, **keywords|
      original.call(**keywords).tap do
        entered << true
        release.pop
      end
    end
    writer = Thread.new { Legion::Apollo::Local.ingest(**args) }
    expect(entered.pop(timeout: 5)).to be true
    args[:content].replace('changed after validation')
    args[:publication][:task_reference][:task_id] = 99
    release << true
    expect(writer.value).to include(publication_status: :accepted)
    expect(knowledge.first[:content]).to eq(original_content)
    expect(receipts.first[:task_id]).to eq(1)
  ensure
    release&.push(true)
    writer&.join
  end

  it 'reopens committed receipts after lost acknowledgment without TTL, FTS or knowledge renewal' do
    first = event(number: 1)
    allow(Legion::Apollo::Local::Publication).to receive(:new).and_wrap_original do |constructor, **keywords|
      constructor.call(**keywords).tap do |operation|
        allow(operation).to receive(:commit).and_wrap_original do |commit|
          commit.call
          raise IOError, 'acknowledgment lost after commit'
        end
      end
    end
    expect(Legion::Apollo::Local.ingest(**first)).to include(error: :publication_storage_error)
    allow(Legion::Apollo::Local::Publication).to receive(:new).and_call_original
    row = knowledge.first
    Legion::Apollo::Local.shutdown
    db.disconnect
    reopened = Sequel.sqlite(path)
    allow(Legion::Data::Local).to receive(:connection).and_return(reopened)
    Legion::Apollo::Local.start
    expect(Legion::Apollo::Local.ingest(**first)).to include(mode: :deduplicated, id: row[:id],
                                                             publication_status: :accepted)
    reopened_rows = Legion::Data::Model::Local::Apollo::Knowledge.on(database: reopened)
    expect(reopened_rows.all).to eq([row])
    reopened_rows.where(id: row[:id]).update(expires_at: Time.utc(2000).iso8601(3))
    expect(Legion::Apollo::Local.ingest(**first)).to include(mode: :deduplicated)
    expect(reopened_rows.first[:expires_at]).to eq(Time.utc(2000).iso8601(3))
    expect(Legion::Data::Model::Local::Apollo::KnowledgeFts.on(database: reopened).count).to eq(1)
    expect(Legion::Data::Model::Local::Apollo::PublicationReceipt.on(database: reopened).count).to eq(1)
    head = predecessor(event_id: first[:publication][:event_id])[:publication_head]
    expect(head).to include(event_id: first[:publication][:event_id])
  ensure
    reopened&.disconnect
  end

  it 'rejects changed content, task, scope and predecessor and acknowledges an older committed effect as superseded' do
    first = event(number: 1)
    expect(Legion::Apollo::Local.ingest(**first)).to include(success: true)
    changed = event(number: 1, lesson: 'Different bytes')
    expect(Legion::Apollo::Local.ingest(**changed)).to include(error: :conflicting_publication)
    %i[task_id scope_sha256].each do |key|
      reference = first[:publication][:task_reference].merge(key => (key == :task_id ? 99 : 'b' * 64))
      record = Legion::JSON.load(first[:content]).merge(task_reference: reference)
      args = first.merge(content:     Legion::JSON.dump(record),
                         publication: first[:publication].merge(task_reference: reference))
      expect(Legion::Apollo::Local.ingest(**args)).to include(error: :conflicting_publication)
    end
    second = event(number: 2, predecessor: first[:publication][:event_id])
    expect(Legion::Apollo::Local.ingest(**second)).to include(success: true)
    expect(Legion::Apollo::Local.ingest(**first)).to include(mode: :deduplicated, publication_status: :superseded)
    expect(knowledge.where(is_latest: true).count).to eq(2)
  end

  it 'imports only an exact existing legacy predecessor without renewing it' do
    legacy = event(number: 1)
    ordinary = legacy.except(:publication)
    expect(Legion::Apollo::Local.ingest(**ordinary)).to include(success: true)
    before = knowledge.first
    head = predecessor(event_id: event(number: 2)[:publication][:event_id])
    expect(head[:publication_head]).to include(event_id: legacy[:publication][:event_id], legacy: true)
    next_event = event(number: 2, predecessor: legacy[:publication][:event_id])
    expect(Legion::Apollo::Local.ingest(**next_event)).to include(publication_status: :accepted)
    expect(knowledge.where(id: before[:id]).first).to eq(before)
    expect(receipts.order(:accepted_sequence).map(:knowledge_id)).to eq(knowledge.order(:id).map(:id))
    unledgered = event(number: 3).except(:publication)
    expect(Legion::Apollo::Local.ingest(**unledgered)).to include(success: true)
    expect(predecessor(event_id: 'f' * 64)).to include(error: :publication_history_unavailable, complete: false)
  end

  it 'uses the durable head without decoding older knowledge while refusing a new unledgered append' do
    legacy = event(number: 1)
    expect(Legion::Apollo::Local.ingest(**legacy.except(:publication))).to include(success: true)
    accepted = event(number: 2, predecessor: legacy[:publication][:event_id])
    expect(Legion::Apollo::Local.ingest(**accepted)).to include(publication_status: :accepted)
    knowledge.where(id: 1).update(content: 'old source no longer decodable')
    expect(predecessor(event_id: 'f' * 64)[:publication_head]).to include(event_id: accepted[:publication][:event_id])
    expect(Legion::Apollo::Local.ingest(**event(number: 3).except(:publication))).to include(success: true)
    expect(predecessor(event_id: 'f' * 64)).to include(error: :publication_history_unavailable)
  end

  it 'refuses importing a legacy event already committed to a different scope' do
    original = event(number: 1)
    expect(Legion::Apollo::Local.ingest(**original)).to include(success: true)
    allow(self).to receive(:scope_digest).and_return('b' * 64)
    duplicate_identity = event(number: 1)
    expect(Legion::Apollo::Local.ingest(**duplicate_identity.except(:publication))).to include(success: true)
    expect(predecessor(event_id: 'f' * 64)).to include(error: :publication_history_unavailable)
    next_event = event(number: 2, predecessor: original[:publication][:event_id])
    expect(Legion::Apollo::Local.ingest(**next_event)).to include(error: :publication_history_unavailable)
    expect(receipts.count).to eq(1)
  end

  it 'refuses malformed legacy evidence, erased predecessors and missing receipt schema' do
    seed(id: 1, content: 'malformed')
    expect(predecessor(event_id: 'f' * 64)).to include(error: :publication_history_unavailable)
    knowledge.delete
    erased = event(number: 1)
    expect(Legion::Apollo::Local.ingest(**erased)).to include(publication_status: :accepted)
    receipts.where(event_id: erased[:publication][:event_id]).delete
    knowledge.delete
    missing = event(number: 2, predecessor: erased[:publication][:event_id])
    expect(Legion::Apollo::Local.ingest(**missing)).to include(error: :publication_predecessor_unavailable)
    expect(knowledge.count).to eq(0)
    expect(receipts.count).to eq(1)
    db.rename_table(:local_knowledge_publication_receipts, :withheld_receipts)
    expect(predecessor(event_id: 'f' * 64)).to include(error: :publication_history_unavailable)
    expect(Legion::Apollo::Local.ingest(**event(number: 3))).to include(error: :publication_storage_error)
  end

  it 'rolls back the complete publication on FTS failure and makes no embedding request' do
    allow(Legion::Apollo::Local).to receive(:generate_embedding).and_raise('unexpected embedding')
    allow(Legion::Data::Model::Local::Apollo::KnowledgeFts).to receive(:on).and_raise(Sequel::DatabaseError,
                                                                                      'failed FTS')
    expect(Legion::Apollo::Local.ingest(**event(number: 1))).to include(error:              :publication_storage_error,
                                                                        publication_status: :unresolved)
    expect(knowledge.count).to eq(0)
    expect(receipts.count).to eq(0)
  end

  it 'rolls back conditional publication when the same source metadata insert fails' do
    allow(Legion::Data::Model::Local::Apollo::SourceLink).to receive(:on).and_raise(Sequel::DatabaseError,
                                                                                    'source unavailable')
    result = Legion::Apollo::Local.ingest(**event(number: 1), source_uri: 'fixture://source')
    expect(result).to include(error: :publication_storage_error, publication_status: :unresolved)
    expect(knowledge.count).to eq(0)
    expect(receipts.count).to eq(0)
  end

  it 'upgrades the published store through public Apollo startup and reopens its migrated schema' do
    saved = nil
    previous = nil
    adapter = Legion::Data::Local
    saved = adapter.instance_variables.to_h { |name| [name, adapter.instance_variable_get(name)] }
    selected_path = File.join(directory, 'selected.sqlite')
    previous = Sequel.sqlite(selected_path)
    Sequel::TimestampMigrator.new(previous, Legion::Apollo::Local::MIGRATION_PATH,
                                  table: :schema_migrations_apollo_local, target: 6).run
    old_rows = Legion::Data::Model::Local::Apollo::Knowledge.on(database: previous)
    old_rows.insert(content: 'legacy ordinary source', raw_content: 'original bytes',
                    content_hash: 'legacy-source', tags: '[]',
                    expires_at: Time.utc(2099).iso8601(3), created_at: Time.utc(2026).iso8601(3),
                    updated_at: Time.utc(2026).iso8601(3))
    legacy = old_rows.first
    index = Legion::Data::Model::Local::Apollo::KnowledgeFts.on(database: previous)
    index.insert(rowid: legacy[:id], content: legacy[:content], tags: legacy[:tags])
    previous.disconnect
    Legion::Apollo.shutdown
    adapter.reset!
    allow(adapter).to receive(:connected?).and_call_original
    allow(adapter).to receive(:connection).and_call_original
    allow(adapter).to receive(:register_migrations).and_call_original
    Legion::Settings.merge_settings(:data, Legion::Data::Settings.default)
    adapter.setup(database: selected_path)
    Legion::Apollo.start
    expect(Legion::Apollo::Local.started?).to be true
    expect(adapter.registered_migrations).to include(apollo_local: Legion::Apollo::Local::MIGRATION_PATH)
    index = adapter.connection.indexes(Legion::Data::Model::Local::Apollo::PublicationReceipt.table_name)
    expect(index.fetch(:idx_local_publication_event_id)[:columns]).to eq([:event_id])
    expect(Legion::Data::Model::Local::Apollo::PublicationReceipt.on(database: adapter.connection).count).to eq(0)
    migrated = Legion::Data::Model::Local::Apollo::Knowledge.on(database: adapter.connection)
    expect(migrated.first).to eq(legacy)
    args = event(number: 1)
    accepted = Legion::Apollo::Local.ingest(**args)
    expect(accepted).to include(publication_status: :accepted)
    expect(Legion::Apollo::Local.ingest(content:      'ordinary new source',
                                        source_agent: 'éditeur-é')).to include(success: true)
    Legion::Apollo.shutdown
    adapter.shutdown
    # A compatible behavior rollback retains these exact forward migration files.
    adapter.setup(database: selected_path)
    Legion::Apollo.start
    expect(Legion::Apollo::Local.started?).to be true
    expect(Legion::Apollo::Local.ingest(**args)).to include(mode: :deduplicated, id: accepted[:id])
    expect(Legion::Apollo::Local.query(text: 'ordinary new source')[:count]).to eq(1)
    result = Legion::Apollo.query(text: 'legacy', scope: :local)
    expect(result[:entries].first).to include(content:     'legacy ordinary source',
                                              raw_content: 'original bytes')
  ensure
    Legion::Apollo.shutdown
    if adapter && saved
      adapter.shutdown
      adapter.instance_variables.each { |name| adapter.remove_instance_variable(name) }
      saved.each { |name, value| adapter.instance_variable_set(name, value) }
    end
    previous&.disconnect
  end

  it 'rejects malformed opt-in inputs even when the optional database library is absent' do
    library = Sequel
    Legion::Apollo::Local.shutdown
    hide_const('Sequel')
    expect { Legion::Apollo::Local.ingest(content: 'invalid', publication: false) }.to raise_error(ArgumentError)
    expect { Legion::Apollo::Local.query_by_tags(tags: [], scope: false) }.to raise_error(ArgumentError)
  ensure
    stub_const('Sequel', library)
  end

  it 'validates exact content and local technical scope without ordinary ingest fallback' do
    args = event(number: 1)
    [args.merge(scope: :all), args.merge(access_scope: 'global'), args.merge(is_inference: true),
     args.merge(identity_id: 1), args.merge(content: args[:content].delete_prefix('{')),
     args.merge(publication: false),
     args.merge(tags: Array.new(Legion::Apollo::Settings::MAX_TAGS) { |index| "tag#{index}" } + ['gaia_private']),
     args.merge(publication: args[:publication].except(:predecessor_event_id))].each do |invalid|
      expect { Legion::Apollo::Local.ingest(**invalid) }.to raise_error(ArgumentError)
    end
    Legion::Apollo.start
    expect { Legion::Apollo.ingest(**args, scope: :global) }.to raise_error(ArgumentError)
    expect(Legion::Apollo.ingest(**args)).to include(publication_status: :accepted)
  end
end
