# frozen_string_literal: true

require 'legion/data/models/local/apollo'

module Legion
  module Data
    module Model
      module Local
        module Apollo
          # A directed edge in the local knowledge graph.
          class Relationship < Sequel::Model(
            Legion::Data::Local.connection
          ).Model(:local_relationships)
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
