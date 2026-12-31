# frozen_string_literal: true

module Legion
  module Apollo
    module Local
      # Compatibility operations for existing tracker snapshots.
      module Snapshots
        include Legion::Logging::Helper

        def gaia_entries(tags:, **)
          return not_started_error unless local_db_usable?
          return private_state_error unless Legion::Apollo::Helpers::GaiaState.scoped_tags?(tags: tags)

          rows = knowledge_rows
          results = rows.tracker_snapshots(tags: tags).all
          return gaia_storage_error unless results.all? { |row| rows.tracker_snapshot?(row) }

          { success: true, results: results, count: results.size }
        rescue Sequel::Error, Legion::JSON::ParseError => e
          snapshot_failure(e, operation: :apollo_gaia_entries)
        end

        def delete_gaia_entries(tags:, **, &owned)
          return not_started_error unless local_db_usable?
          return private_state_error unless owned && Legion::Apollo::Helpers::GaiaState.owner_pair?(tags: tags)

          count = Legion::Apollo::Local::WRITE_MUTEX.synchronize { knowledge_rows.erase_tracker_snapshots(tags: tags, &owned) }
          { success: true, count: count }
        rescue Sequel::Error, Legion::JSON::ParseError, IOError, SystemCallError => e
          raise e.wrapped_exception if e.is_a?(Sequel::Error) && e.wrapped_exception.is_a?(ArgumentError)

          snapshot_failure(e, operation: :apollo_delete_gaia_entries)
        end

        private

        def snapshot_failure(error, operation:)
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: error.class.name)
          handle_exception(failure, level: :warn, operation: operation)
          gaia_storage_error
        end

        def private_write?(content:, tags:, access_scope:, options:)
          Legion::Apollo::Helpers::GaiaState.restricted?(payload: options.merge(content: content, tags: tags,
                                                                                access_scope: access_scope))
        end

        def protected_parent?(parent_id:)
          return false unless parent_id

          row = knowledge_rows.first(id: parent_id)
          row && Legion::Apollo::Helpers::GaiaState.protected_row?(row: row)
        end

        def private_state_error
          { success: false, error: :private_gaia_state }
        end

        def gaia_storage_error
          { success: false, error: :gaia_storage_unavailable }
        end
      end
    end
  end
end
