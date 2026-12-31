# frozen_string_literal: true

module Legion
  module Apollo
    module Local
      # Local text retrieval and tier projection.
      module Retrieval
        include Legion::Logging::Helper

        def query(text:, limit: nil, min_confidence: nil, tags: nil, **options)
          return not_started_error unless started?

          input = options.merge(text: text, tags: tags)
          return empty_query(options[:tier]) if Legion::Apollo::Helpers::GaiaState.restricted?(payload: input)

          text = normalize_text_input(text)
          filters = query_options(options, text: text, limit: limit, min_confidence: min_confidence, tags: tags)
          ranked_results(text: text, filters: filters)
        rescue Sequel::Error => e
          handle_exception(e, level: :error, operation: 'apollo.local.query', limit: limit, tag_count: Array(tags).size)
          { success: false, error: e.message }
        end

        def retrieve(text:, limit: nil, **)
          query(text: text, limit: limit, **)
        end

        def graph(**)
          Legion::Apollo::Local::Graph
        end

        private

        def empty_query(tier)
          { success: true, results: [], count: 0, mode: :local, tier: tier }
        end

        def query_options(options, text:, limit:, min_confidence:, tags:)
          local = Legion::Settings[:apollo][:local]
          normalized_tags = Legion::Apollo::Helpers::TagNormalizer.normalize(tags: Array(tags))
          filters = options.merge(limit: limit || local[:default_limit],
                                  min_confidence: min_confidence || local[:min_confidence],
                                  tags: normalized_tags, as_of: normalize_temporal_value(options[:as_of]))
          log.info do
            "Legion::Apollo::Local query executing text_length=#{text.length} limit=#{filters[:limit]} " \
              "min_confidence=#{filters[:min_confidence]} tag_count=#{filters[:tags].size}"
          end
          filters
        end

        def query_candidates(text:, filters:)
          multiplier = Legion::Settings[:apollo][:local][:fts_candidate_multiplier]
          fts_search(text, as_of: filters[:as_of]) do |rows|
            visible = filter_candidates(
              rows.lazy, min_confidence: filters[:min_confidence], tags: filters[:tags], options: filters
            )
            visible.take(filters[:limit] * multiplier).force
          end
        end

        def ranked_results(text:, filters:)
          candidates = query_candidates(text: text, filters: filters)
          tier = filters[:tier]
          candidates = cosine_rerank(text: text, candidates: candidates) if candidates.any?
          results = candidates.first(filters[:limit])
          results = results.map { |row| project_tier(row, tier) } if tier

          log.info { "Legion::Apollo::Local query completed count=#{results.size}" }
          { success: true, results: results, count: results.size, mode: :local, tier: tier }
        end

        def fts_search(text, as_of: nil, &)
          now = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
          rows = Legion::Data::Model::Local::Apollo::Knowledge.on(database: Legion::Data::Local.connection)
                                                              .active(now: now, as_of: as_of)
          return yield rows if text.strip.empty?

          tokens = text.scan(/[\p{L}\p{N}_]+/)
          return yield ilike_search(text, rows: rows) if tokens.empty?

          search_tokens(text: text, tokens: tokens, rows: rows, &)
        end

        def search_tokens(text:, tokens:, rows:)
          terms = tokens.map { |token| %("#{token}") }.join(' ')
          yield rows.full_text(terms: terms)
        rescue Sequel::DatabaseError => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: 'apollo.local.fts_search', fallback: :ilike)
          yield ilike_search(text, rows: rows)
        end

        def ilike_search(text, rows:)
          rows.where(Sequel.ilike(:content, "%#{rows.escape_like(text)}%"))
        end

        def project_tier(entry, tier)
          return entry unless %i[l0 l1].include?(tier)

          lengths = Legion::Settings[:apollo][:local][:summary_length]
          fields = entry.slice(:id, :content_hash, :confidence, :tags, :source_agent, :source_channel,
                               :knowledge_domain, :is_inference, :is_latest)
          fields.merge(summary: entry[:"summary_#{tier}"] || entry[:content]&.slice(0, lengths[tier]))
        end
      end
    end
  end
end
