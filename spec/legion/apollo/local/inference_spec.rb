# frozen_string_literal: true

require 'spec_helper'
require 'sequel'
require 'sequel/extensions/migration'

RSpec.describe 'Apollo::Local inference tagging' do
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

  it 'stores is_inference flag on ingest' do
    Legion::Apollo::Local.ingest(content: 'LLM synthesized fact', tags: %w[ai], is_inference: true)
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first(content: 'LLM synthesized fact')
    expect(row[:is_inference]).to be_truthy
  end

  it 'defaults is_inference to false' do
    Legion::Apollo::Local.ingest(content: 'Extracted fact from doc', tags: %w[doc])
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first(content: 'Extracted fact from doc')
    expect(row[:is_inference]).to be_falsey
  end

  it 'uses the default inference confidence when the caller omits the score' do
    Legion::Apollo::Local.ingest(content: 'Inferred knowledge', tags: %w[ai], is_inference: true)
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first(content: 'Inferred knowledge')
    expect(row[:confidence]).to eq(0.35)
  end

  it 'persists local confidence and source relevance overrides, including zero' do
    config = { default_confidence: 0.7, inference_confidence: 0, default_relevance_score: 0.45 }
    Legion::Settings.with_overlay(apollo: { local: config }) do
      entry = Legion::Apollo::Local.ingest(content: 'Original', source_uri: 'fixture://original')
      Legion::Apollo::Local.ingest(content: 'Inference', is_inference: true)
      Legion::Apollo::Local.ingest(content: 'Explicit', confidence: 0)

      rows = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).order(:id)
      expect(rows.select_map(:confidence)).to eq([0.7, 0, 0])
      links = Legion::Apollo::Local.source_links_for(entry_id: entry[:id])
      expect(links[:links]).to contain_exactly(include(relevance_score: 0.45))
    end
  end

  it 'preserves a false default and explicit overrides when selecting inferences and old revisions' do
    first = Legion::Apollo::Local.ingest(content: 'Rule one')
    Legion::Apollo::Local.ingest(content: 'Rule two', parent_knowledge_id: first[:id])
    Legion::Apollo::Local.ingest(content: 'Rule inferred', is_inference: true)
    Legion::Settings.with_overlay(apollo: { local: { include_inferences: false, include_history: true } }) do
      selected = Legion::Apollo::Local.query(text: 'Rule')
      expect(selected[:results].map { |row| row[:content] }).to contain_exactly('Rule one', 'Rule two')
      explicit = Legion::Apollo::Local.query(text: 'Rule', include_history: false, include_inferences: true)
      expect(explicit[:results].map { |row| row[:content] }).to contain_exactly('Rule two', 'Rule inferred')
    end
  end

  it 'respects explicit confidence even for inferences' do
    Legion::Apollo::Local.ingest(content: 'High confidence inference', tags: %w[ai], is_inference: true,
                                 confidence: 0.8)
    row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: db).first(content: 'High confidence inference')
    expect(row[:confidence]).to eq(0.8)
  end

  it 'query includes inferences by default' do
    Legion::Apollo::Local.ingest(content: 'Extracted: Ruby is great', tags: %w[lang])
    Legion::Apollo::Local.ingest(content: 'Inferred: Ruby community is strong', tags: %w[lang], is_inference: true)
    result = Legion::Apollo::Local.query(text: 'Ruby', tags: %w[lang])
    expect(result[:results].size).to eq(2)
  end

  it 'query filters out inferences when include_inferences: false' do
    Legion::Apollo::Local.ingest(content: 'Extracted: Python is popular', tags: %w[lang])
    Legion::Apollo::Local.ingest(content: 'Inferred: Python will dominate', tags: %w[lang], is_inference: true)
    result = Legion::Apollo::Local.query(text: 'Python', tags: %w[lang], include_inferences: false)
    contents = result[:results].map { |r| r[:content] }
    expect(contents).to include('Extracted: Python is popular')
    expect(contents).not_to include('Inferred: Python will dominate')
  end
end
