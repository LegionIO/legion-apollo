# frozen_string_literal: true

require 'legion/data/models/local/apollo'

module Legion
  module Data
    module Model
      module Local
        module Apollo
          # Original source and extraction metadata for a local entry.
          class SourceLink < Sequel::Model(
            Legion::Data::Local.connection
          ).Model(:local_source_links)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            many_to_one :entry, class: 'Legion::Data::Model::Local::Apollo::Knowledge', key: :entry_id
            dataset_module do
              def record(entry_id:, options:, **)
                source = options.slice(:source_uri, :source_hash, :extraction_method)
                relevance = options[:relevance_score] || Legion::Settings[:apollo][:local][:default_relevance_score]
                insert(source.merge(entry_id: entry_id, relevance_score: relevance,
                                    created_at: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')))
              end
            end
          end
        end
      end
    end
  end
end
