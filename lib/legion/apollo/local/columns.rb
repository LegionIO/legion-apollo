# frozen_string_literal: true

module Legion
  module Apollo
    module Local
      # Columns shared by local knowledge inserts and updates.
      module Columns
        include Legion::Logging::Helper

        SOURCE_FIELDS = %i[source_channel source_agent submitted_by identity_canonical_name identity_principal_id
                           identity_id].freeze
        LINEAGE_FIELDS = %i[forget_reason parent_knowledge_id supersession_type].freeze
        UPDATE_FIELDS = (SOURCE_FIELDS + %i[confidence access_scope embedding embedded_at expires_at]).freeze

        private

        def build_ingest_row(content:, raw_content:, hash:, tags:, **options)
          options.slice(*SOURCE_FIELDS, *LINEAGE_FIELDS)
                 .merge(ingest_defaults(options))
                 .merge(content: content, raw_content: raw_content, content_hash: hash, tags: Legion::JSON.dump(tags))
                 .merge(temporal_columns(options)).merge(timestamp_columns)
        end

        def ingest_defaults(options)
          local = Legion::Settings[:apollo][:local]
          inference = options[:is_inference] == true
          confidence = inference ? local[:inference_confidence] : local[:default_confidence]
          { confidence: options[:confidence] || confidence, is_inference: inference,
            access_scope: options[:access_scope] || 'global' }
        end

        def upsert_columns(existing:, content:, tags:, options:)
          metadata = existing.slice(*UPDATE_FIELDS).merge(options.slice(*UPDATE_FIELDS))
          temporal = existing.slice(:valid_from, :valid_to).merge(options.slice(:valid_from, :valid_to))
          metadata.merge(upsert_text(existing: existing, content: content, tags: tags, options: options))
                  .merge(temporal_columns(temporal))
                  .merge(access_scope: metadata[:access_scope] || 'global', updated_at: timestamp_columns[:updated_at])
        end

        def upsert_text(existing:, content:, tags:, options:)
          raw = options.fetch(:raw_content) do
            existing[:raw_content] unless existing[:raw_content] == existing[:content]
          end
          { content: content, raw_content: normalize_raw_content_input(raw, fallback: content),
            content_hash: storage_hash(content: content, tags: tags, options: options), tags: Legion::JSON.dump(tags) }
        end

        def temporal_columns(options)
          { valid_from: normalize_temporal_value(options[:valid_from]),
            valid_to:   normalize_temporal_value(options[:valid_to]) }
        end

        def timestamp_columns
          now = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
          { created_at: now, updated_at: now }
        end

        def compute_expires_at
          years = Legion::Settings[:apollo][:local][:retention_years]
          (Time.now.utc + (years * 365.25 * 24 * 3600)).strftime('%Y-%m-%dT%H:%M:%S.%LZ')
        end

        def normalize_temporal_value(value)
          return if value.nil?

          text = value.respond_to?(:utc) ? value.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ') : value.to_s.strip
          Time.parse(text).utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ') unless text.empty?
        rescue ArgumentError => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_parse_temporal_value)
          nil
        end

        def content_hash(content)
          Digest::MD5.hexdigest(content.to_s.strip.downcase.gsub(/\s+/, ' '))
        end

        def storage_hash(content:, tags:, options:)
          return content_hash(content) unless Legion::Apollo::Helpers::GaiaState.reserved_tags?(tags: tags)

          Digest::SHA256.hexdigest(Legion::JSON.dump(['gaia', tags, options[:access_scope], content]))[0, 32]
        end
      end
    end
  end
end
