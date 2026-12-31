# frozen_string_literal: true

module Legion
  module Apollo
    module Local
      # Exact-tag updates for existing local knowledge clients.
      module Upserts
        include Legion::Logging::Helper

        private

        def persist_entry(content:, tags:, snapshot:, options:)
          connection = @connection
          duplicate = check_upsert_duplicate(content: content, tags: tags, options: options)
          return duplicate if duplicate

          fields = embedding_columns(content: content, options: options, snapshot: snapshot)
          return not_started_error unless started? && connection.equal?(@connection)

          persist_upsert(content: content, tags: tags, options: options, fields: fields, snapshot: snapshot)
        rescue Sequel::Error, IOError, SystemCallError, Legion::JSON::ParseError => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_local_write_entry, tag_count: tags.size)
          snapshot ? gaia_storage_error : { success: false, error: e.message }
        end

        def check_upsert_duplicate(content:, tags:, options:)
          hash = storage_hash(content: content, tags: tags, options: options)
          Legion::Apollo::Local::WRITE_MUTEX.synchronize do
            rows = Legion::Data::Model::Local::Apollo::Knowledge.on(database: Legion::Data::Local.connection)
            next unless rows.where(tags: Legion::JSON.dump(tags)).empty?

            deduplicated_ingest(hash, expires_at: options[:expires_at])
          end
        end

        def persist_upsert(content:, tags:, options:, fields:, snapshot:)
          tag_json = Legion::JSON.dump(tags)
          Legion::Apollo::Local::WRITE_MUTEX.synchronize do
            existing = Legion::Data::Model::Local::Apollo::Knowledge.on(database: @connection).first(tags: tag_json)
            return insert_upsert(content: content, tags: tags, fields: fields, options: options) unless existing
            return private_state_error if !snapshot && Legion::Apollo::Helpers::GaiaState.protected_row?(row: existing)

            update_upsert_entry(existing: existing, content: content, tags: tags,
                                opts: options.merge(fields))
          end
        end

        def insert_upsert(content:, tags:, fields:, options:)
          result = ingest_without_lock(content: content, tags: tags, embedding_fields: fields, **options)
          result[:mode] = :inserted if result[:mode] == :local
          result
        end
      end
    end
  end
end
