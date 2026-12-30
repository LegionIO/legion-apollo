# frozen_string_literal: true

module Legion
  module Apollo
    module Local
      # Ordinary local ingestion and text preparation.
      module Ingestion
        include Legion::Logging::Helper

        def ingest(content:, tags: [], access_scope: 'global', publication: nil, **options)
          unless publication.nil?
            return Legion::Apollo::Local::Publication.new(
              content: content, tags: tags, options: options.merge(access_scope: access_scope), publication: publication
            ).call
          end
          return not_started_error unless started?

          ordinary_ingest(content: content, tags: tags, options: options.merge(access_scope: access_scope))
        end

        def write_entry(content:, tags: [], access_scope: 'global', **opts)
          return not_started_error unless started?
          return private_state_error if protected_parent?(parent_id: opts[:parent_knowledge_id])

          snapshot = private_write?(content: content, tags: tags, access_scope: access_scope, options: opts)
          sorted = entry_tags(tags: tags, snapshot: snapshot, source: opts[:source_channel], scope: access_scope)
          return private_state_error unless sorted

          opts = inject_identity_context(opts) unless snapshot
          persist_entry(content: normalize_text_input(content), tags: sorted, snapshot: snapshot,
                        options: opts.merge(access_scope: access_scope.to_s))
        end

        private

        def ordinary_ingest(content:, tags:, options:)
          return private_state_error if private_write?(content: content, tags: tags,
                                                       access_scope: options[:access_scope], options: options)
          return private_state_error if protected_parent?(parent_id: options[:parent_knowledge_id])

          tags = Legion::Apollo::Helpers::TagNormalizer.normalize(tags: Array(tags))
          return private_state_error if Legion::Apollo::Helpers::GaiaState.reserved_tags?(tags: tags)

          ingest_content(content: normalize_text_input(content), tags: tags, options: options)
        rescue Sequel::Error, IOError, SystemCallError, RuntimeError, Legion::JSON::ParseError => e
          raise if e.is_a?(FrozenError)

          ingestion_failure(e, tags: tags)
        end

        def ingestion_failure(error, tags:)
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: error.class.name)
          handle_exception(failure, level: :error, operation: 'apollo.local.ingest', tag_count: Array(tags).size)
          { success: false, error: error.message }
        end

        def ingest_content(content:, tags:, options:)
          hash = content_hash(content)
          duplicate = Legion::Apollo::Local::WRITE_MUTEX.synchronize do
            deduplicated_ingest(hash, expires_at: options[:expires_at])
          end
          duplicate || persist_ingest(content: content, tags: tags, options: options)
        end

        def ingest_columns(content:, tags:, hash:, options:)
          log.info do
            "Legion::Apollo::Local ingest accepted content_length=#{content.to_s.length} " \
              "tags=#{tags.size} source_channel=#{options[:source_channel]}"
          end
          raw = normalize_raw_content_input(options[:raw_content], fallback: content)
          build_ingest_row(content: content, raw_content: raw, hash: hash, tags: tags, **options.except(:raw_content))
        end

        def duplicate_after_conflict(hash:, options:, error:)
          duplicate = deduplicated_ingest(hash, expires_at: options[:expires_at])
          raise error unless duplicate

          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: error.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_duplicate_ingest)
          duplicate
        end

        def persist_ingest(content:, tags:, options:)
          connection = @connection
          embedding_fields = embedding_columns(content: content, options: options)
          Legion::Apollo::Local::WRITE_MUTEX.synchronize do
            return not_started_error unless started? && connection.equal?(@connection)

            ingest_without_lock(content: content, tags: tags, embedding_fields: embedding_fields,
                                **inject_identity_context(options))
          end
        end

        def entry_tags(tags:, snapshot:, source:, scope:)
          unless snapshot
            normalized = Legion::Apollo::Helpers::TagNormalizer.normalize(tags: Array(tags))
            return normalized.sort unless Legion::Apollo::Helpers::GaiaState.reserved_tags?(tags: normalized)

            return
          end
          return unless Legion::Apollo::Helpers::GaiaState.snapshot?(tags: tags, source_channel: source,
                                                                     access_scope: scope)

          tags.uniq.sort
        end

        def ingest_without_lock(content:, tags:, embedding_fields:, **options)
          hash = storage_hash(content: content, tags: tags, options: options)
          duplicate = deduplicated_ingest(hash, expires_at: options[:expires_at])
          return duplicate if duplicate

          row = ingest_columns(content: content, tags: tags, hash: hash, options: options).merge(embedding_fields)
          id = persist_ingest_row(row, options.except(:raw_content))
          { success: true, mode: :local, id: id }
        rescue Sequel::UniqueConstraintViolation => e
          duplicate_after_conflict(hash: hash, options: options, error: e)
        end
      end
    end
  end
end
