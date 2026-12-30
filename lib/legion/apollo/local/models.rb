# frozen_string_literal: true

require 'legion/data/local'
require 'legion/data/models/local'
require 'legion/logging/helper'

module Legion
  module Data
    module Model
      module Local
        # Apollo owns the schema. Load these classes after its local migrations
        # and scope each operation to the current SQLite handle with .on.
        module Apollo
          # Locally retained knowledge and private tracker snapshots.
          class Knowledge < Sequel::Model(Legion::Data::Local.connection).Model(:local_knowledge)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            one_to_many :source_links, class: 'Legion::Data::Model::Local::Apollo::SourceLink', key: :entry_id

            dataset_module do
              def active(now:, as_of: nil, **)
                rows = where { expires_at > now }
                return rows unless as_of

                rows.where { (valid_from =~ nil) | (valid_from <= as_of) }
                    .where { (valid_to =~ nil) | (valid_to >= as_of) }
              end

              def matching_tags(tags:, **)
                tags.reduce(self) do |rows, tag|
                  rows.where(Sequel.lit('EXISTS (SELECT 1 FROM json_each(?) WHERE value = ?)',
                                        Sequel.identifier(:tags), tag))
                end
              end

              def full_text(terms:, **)
                index = Legion::Data::Model::Local::Apollo::KnowledgeFts.table_name
                join(index, rowid: :id)
                  .select_all(Legion::Data::Model::Local::Apollo::Knowledge.table_name)
                  .where(Sequel.lit('? MATCH ?', Sequel.identifier(index), terms))
                  .order(Sequel.qualify(index, :rank))
              end
            end
          end

          # Minimal durable commitments for opt-in conditional local writes.
          class PublicationReceipt < Sequel::Model(Legion::Data::Local.connection).Model(:local_knowledge_publication_receipts)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local
          end

          # SQLite FTS5 external-content index keyed by the knowledge row ID.
          class KnowledgeFts < Sequel::Model(Legion::Data::Local.connection).Model(:local_knowledge_fts)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            set_primary_key :rowid
          end

          # Original source and extraction metadata for an entry.
          class SourceLink < Sequel::Model(Legion::Data::Local.connection).Model(:local_source_links)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            many_to_one :entry, class: 'Legion::Data::Model::Local::Apollo::Knowledge', key: :entry_id
          end

          # A node in the local knowledge graph.
          class Entity < Sequel::Model(Legion::Data::Local.connection).Model(:local_entities)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            one_to_many :incoming, class: 'Legion::Data::Model::Local::Apollo::Relationship', key: :target_entity_id
            one_to_many :outgoing, class: 'Legion::Data::Model::Local::Apollo::Relationship', key: :source_entity_id
          end

          # A directed edge in the local knowledge graph.
          class Relationship < Sequel::Model(Legion::Data::Local.connection).Model(:local_relationships)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            many_to_one :source, class: 'Legion::Data::Model::Local::Apollo::Entity', key: :source_entity_id
            many_to_one :target, class: 'Legion::Data::Model::Local::Apollo::Entity', key: :target_entity_id
          end
        end
      end
    end
  end
end
