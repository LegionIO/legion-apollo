# frozen_string_literal: true

require 'legion/data/models/local/apollo'

module Legion
  module Data
    module Model
      module Local
        module Apollo
          # External-content full-text index for local knowledge.
          class KnowledgeFts < Sequel::Model(
            Legion::Data::Local.connection
          ).Model(:local_knowledge_fts)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            set_primary_key :rowid
          end
        end
      end
    end
  end
end
