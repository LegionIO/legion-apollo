# frozen_string_literal: true

module Legion
  module Apollo
    module Local
      # Ordinary writes through named local Data models.
      module Persistence
        include Legion::Logging::Helper

        private

        def knowledge_rows
          Legion::Data::Model::Local::Apollo::Knowledge.on(database: @connection)
        end

        def persist_ingest_row(row, options = {})
          id = knowledge_rows.insert_entry(row: row, options: options)
          log.info { "Legion::Apollo::Local ingest stored id=#{id}" }
          id
        rescue Sequel::DatabaseError => e
          raise e.wrapped_exception if e.wrapped_exception.is_a?(ArgumentError)

          raise
        end

        def deduplicated_ingest(hash, expires_at: nil)
          knowledge_rows.duplicate_entry(hash: hash, expires_at: expires_at || compute_expires_at,
                                         now: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ'))
        end

        def update_upsert_entry(existing:, content:, tags:, opts:, **)
          values = upsert_columns(existing: existing, content: content, tags: tags, options: opts)
          knowledge_rows.replace_entry(id: existing[:id], values: values)
          { success: true, mode: :updated, id: existing[:id] }
        rescue Sequel::DatabaseError => e
          raise e.wrapped_exception if e.wrapped_exception.is_a?(ArgumentError)

          raise
        end
      end
    end
  end
end
