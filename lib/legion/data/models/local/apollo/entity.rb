# frozen_string_literal: true

require 'legion/data/models/local/apollo'

module Legion
  module Data
    module Model
      module Local
        module Apollo
          # A node in the local knowledge graph.
          class Entity < Sequel::Model(
            Legion::Data::Local.connection
          ).Model(:local_entities)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            one_to_many :incoming, class: 'Legion::Data::Model::Local::Apollo::Relationship', key: :target_entity_id
            one_to_many :outgoing, class: 'Legion::Data::Model::Local::Apollo::Relationship', key: :source_entity_id
          end
        end
      end
    end
  end
end
