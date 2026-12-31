# frozen_string_literal: true

require 'spec_helper'
require 'sequel'
require 'sequel/extensions/migration'

RSpec.describe 'local knowledge source index' do
  let(:db) { Sequel.sqlite }
  let(:entries) { Legion::Data::Model::Local::Apollo::Knowledge.on(database: db) }
  let(:time) { Time.utc(2026, 1, 1).iso8601(3) }

  def migrate(version:, **)
    path = File.expand_path('../../../../lib/legion/apollo/local/migrations', __dir__)
    Sequel::TimestampMigrator.new(db, path, table: :schema_migrations_apollo_local, target: version).run
  end

  before do
    migrate(version: 6)
    allow(Legion::Data::Local).to receive_messages(connected?: true, connection: db, register_migrations: nil)
    Legion::Apollo::Local.start
  end

  after do
    Legion::Apollo::Local.shutdown
    db.disconnect
  end

  it 'looks up active observations in reverse insertion order and leaves every record intact across rollback' do
    base = { source_channel: 'task_outcome', source_agent: 'observer', access_scope: 'private', created_at: time,
             updated_at: time, expires_at: Time.utc(2027).iso8601(3) }
    rows = [{}, {}, {}, { source_channel: nil }, { source_agent: nil }, { source_agent: 'other' },
            { is_inference: true }, { is_latest: false }, { identity_id: 4 }, { access_scope: 'global' },
            { expires_at: time }]
    rows.each_with_index do |fields, index|
      entries.insert(base.merge(content: "entry-#{index}", content_hash: "unique-#{index}").merge(fields))
    end
    before = entries.order(:id).all
    recent = entries.active(now: time)
                    .where(source_channel: 'task_outcome', source_agent: 'observer', access_scope: 'private',
                           is_inference: false, is_latest: true, identity_id: nil, identity_principal_id: nil,
                           identity_canonical_name: nil)
                    .select(:content, :created_at, :access_scope, :tags, :source_channel).reverse_order(:id).limit(2)

    # Older SQLite adapters ignore Dataset#explain's query_plan option.
    plan = recent.with_sql("EXPLAIN QUERY PLAN #{recent.sql}")
    source_index = a_string_including('idx_local_knowledge_source')
    expect(plan.map(:detail)).not_to include(source_index)
    migrate(version: 7)
    expect(plan.map(:detail)).to include(source_index)
    expect(recent.map { |row| row[:content] }).to eq(%w[entry-2 entry-1])
    expect(entries.order(:id).all).to eq(before)

    migrate(version: 6)
    expect(plan.map(:detail)).not_to include(source_index)
    expect(entries.order(:id).all).to eq(before)
    migrate(version: 7)
    expect(plan.map(:detail)).to include(source_index)
    expect(entries.order(:id).all).to eq(before)
  end
end
