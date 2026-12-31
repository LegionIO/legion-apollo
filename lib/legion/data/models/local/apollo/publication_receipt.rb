# frozen_string_literal: true

require 'legion/data/models/local/apollo'

module Legion
  module Data
    module Model
      module Local
        module Apollo
          class PublicationReceipt < Sequel::Model(
            Legion::Data::Local.connection
          ).Model(:local_knowledge_publication_receipts)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local
          end
        end
      end
    end
  end
end

require 'legion/data/models/local/apollo/publication_ledger'
Legion::Data::Model::Local::Apollo::PublicationReceipt.dataset_module(
  Legion::Data::Model::Local::Apollo::PublicationLedger
)
