# frozen_string_literal: true

require 'legion/data/models/local/apollo'

module Legion
  module Data
    module Model
      module Local
        module Apollo
          # Locally retained knowledge and supported tracker snapshots.
          class Knowledge < Sequel::Model(
            Legion::Data::Local.connection
          ).Model(:local_knowledge)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            one_to_many :source_links, class: 'Legion::Data::Model::Local::Apollo::SourceLink', key: :entry_id
          end
        end
      end
    end
  end
end

require 'legion/data/models/local/apollo/knowledge_queries'
require 'legion/data/models/local/apollo/knowledge_persistence'
Legion::Data::Model::Local::Apollo::Knowledge.dataset_module(Legion::Data::Model::Local::Apollo::KnowledgeQueries)
Legion::Data::Model::Local::Apollo::Knowledge.dataset_module(Legion::Data::Model::Local::Apollo::KnowledgePersistence)

require 'legion/data/models/local/apollo/knowledge_snapshots'
Legion::Data::Model::Local::Apollo::Knowledge.dataset_module(Legion::Data::Model::Local::Apollo::KnowledgeSnapshots)
