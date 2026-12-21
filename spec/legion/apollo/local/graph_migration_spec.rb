# frozen_string_literal: true

require 'spec_helper'
require 'sequel'
require 'sequel/extensions/migration'

RSpec.describe 'graph tables migration' do
  let(:db) { Sequel.sqlite }

  before do
    migration_path = File.expand_path('../../../../lib/legion/apollo/local/migrations', __dir__)
    Sequel::Migrator.run(db, migration_path, table: :schema_migrations_apollo_local)
    allow(Legion::Data::Local).to receive_messages(connected?: true, connection: db, register_migrations: nil)
    Legion::Apollo::Local.start
  end

  after do
    Legion::Apollo::Local.shutdown
    db.disconnect
  end

  describe 'local_entities table' do
    it 'is created' do
      expect(db.table_exists?(:local_entities)).to be true
    end

    it 'has expected columns' do
      cols = Legion::Data::Model::Local::Apollo::Entity.on(database: db).columns
      %i[id entity_type name domain attributes created_at updated_at].each do |col|
        expect(cols).to include(col), "expected column :#{col}"
      end
    end

    it 'allows inserting an entity' do
      now = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
      id = Legion::Data::Model::Local::Apollo::Entity.on(database: db).insert(
        entity_type: 'service', name: 'my-svc', attributes: '{}', created_at: now, updated_at: now
      )
      expect(id).to be_a(Integer)
    end
  end

  describe 'local_relationships table' do
    let(:entity_id) do
      now = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
      Legion::Data::Model::Local::Apollo::Entity.on(database: db).insert(
        entity_type: 'svc', name: 'a', attributes: '{}', created_at: now, updated_at: now
      )
    end

    it 'is created' do
      expect(db.table_exists?(:local_relationships)).to be true
    end

    it 'has expected columns' do
      cols = Legion::Data::Model::Local::Apollo::Relationship.on(database: db).columns
      %i[id source_entity_id target_entity_id relation_type attributes created_at updated_at].each do |col|
        expect(cols).to include(col), "expected column :#{col}"
      end
    end

    it 'allows inserting a relationship between two entities' do
      now = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
      src = Legion::Data::Model::Local::Apollo::Entity.on(database: db).insert(
        entity_type: 'svc', name: 'src', attributes: '{}', created_at: now, updated_at: now
      )
      tgt = Legion::Data::Model::Local::Apollo::Entity.on(database: db).insert(
        entity_type: 'svc', name: 'tgt', attributes: '{}', created_at: now, updated_at: now
      )
      rel_id = Legion::Data::Model::Local::Apollo::Relationship.on(database: db).insert(
        source_entity_id: src, target_entity_id: tgt,
        relation_type: 'DEPENDS_ON', attributes: '{}',
        created_at: now, updated_at: now
      )
      expect(rel_id).to be_a(Integer)
    end

    it 'prevents duplicate semantic relationships' do
      now = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
      src = Legion::Data::Model::Local::Apollo::Entity.on(database: db).insert(
        entity_type: 'svc', name: 'src', attributes: '{}', created_at: now, updated_at: now
      )
      tgt = Legion::Data::Model::Local::Apollo::Entity.on(database: db).insert(
        entity_type: 'svc', name: 'tgt', attributes: '{}', created_at: now, updated_at: now
      )

      Legion::Data::Model::Local::Apollo::Relationship.on(database: db).insert(
        source_entity_id: src, target_entity_id: tgt,
        relation_type: 'DEPENDS_ON', attributes: '{}',
        created_at: now, updated_at: now
      )

      expect do
        Legion::Data::Model::Local::Apollo::Relationship.on(database: db).insert(
          source_entity_id: src, target_entity_id: tgt,
          relation_type: 'DEPENDS_ON', attributes: '{}',
          created_at: now, updated_at: now
        )
      end.to raise_error(Sequel::UniqueConstraintViolation)
    end
  end
end
