# frozen_string_literal: true

require 'digest'
require 'legion/logging'
require 'legion/apollo/helpers/gaia_state'
require 'legion/apollo/helpers/input'
require 'legion/apollo/local/reference'
require 'legion/apollo/settings'
require 'legion/settings'
require 'socket'
require 'time'
require 'legion/apollo/local/graph'
require 'legion/apollo/helpers/confidence'
require 'legion/apollo/helpers/similarity'
require 'legion/apollo/helpers/tag_normalizer'

module Legion
  module Apollo
    # Node-local Apollo lifecycle and supported public operations.
    module Local
      MIGRATION_PATH = File.expand_path('local/migrations', __dir__).freeze
      LIFECYCLE_MUTEX = Mutex.new
      WRITE_MUTEX = Mutex.new

      extend Legion::Apollo::Helpers::Input

      require 'legion/apollo/local/lifecycle'
      extend Legion::Apollo::Local::Lifecycle

      require 'legion/apollo/local/ingestion'
      extend Legion::Apollo::Local::Ingestion

      require 'legion/apollo/local/upserts'
      extend Legion::Apollo::Local::Upserts

      require 'legion/apollo/local/columns'
      extend Legion::Apollo::Local::Columns

      require 'legion/apollo/local/persistence'
      extend Legion::Apollo::Local::Persistence

      require 'legion/apollo/local/retrieval'
      extend Legion::Apollo::Local::Retrieval

      require 'legion/apollo/local/matching'
      extend Legion::Apollo::Local::Matching

      require 'legion/apollo/local/embeddings'
      extend Legion::Apollo::Local::Embeddings

      require 'legion/apollo/local/snapshots'
      extend Legion::Apollo::Local::Snapshots

      require 'legion/apollo/local/tag_query'
      require 'legion/apollo/local/publication'
      require 'legion/apollo/local/promotion'
      extend Legion::Apollo::Local::Promotion

      class << self
        alias upsert write_entry

        def query_by_tags(tags:, limit: :default, **)
          Legion::Apollo::Local::TagQuery.new(tags: tags, limit: limit, **).call
        end
      end
    end
  end
end
