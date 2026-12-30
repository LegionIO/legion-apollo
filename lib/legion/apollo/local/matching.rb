# frozen_string_literal: true

module Legion
  module Apollo
    module Local
      # Existing visibility, source and tag predicates before ranking.
      module Matching
        include Legion::Logging::Helper

        private

        def filter_candidates(candidates, min_confidence:, tags:, options: {})
          filters = candidate_filters(options).merge(min_confidence: min_confidence, tags: Array(tags).map(&:to_s))
          candidates.select { |row| candidate_visible?(row, filters) }
        end

        def candidate_filters(options)
          defaults = Legion::Settings[:apollo][:local].slice(:include_inferences, :include_history)
          defaults.merge(options).merge(exclude_source_agents: Array(options[:exclude_source_agents]))
        end

        def candidate_visible?(row, filters)
          confident_source?(row, filters) && visible_content?(row, filters) &&
            matching_candidate_tags?(row, filters) && matching_principal?(row, filters[:requesting_principal_id])
        end

        def confident_source?(row, filters)
          (row[:confidence] || 0) >= filters[:min_confidence] &&
            !filters[:exclude_source_agents].include?(row[:source_agent])
        end

        def visible_content?(row, filters)
          !Legion::Apollo::Helpers::GaiaState.protected_row?(row: row) &&
            temporally_valid?(row, filters[:as_of]) && included_history?(row, filters)
        end

        def included_history?(row, filters)
          return false if !filters[:include_inferences] && [1, true].include?(row[:is_inference])

          filters[:include_history] || [nil, 1, true].include?(row[:is_latest])
        end

        def matching_candidate_tags?(row, filters)
          tags = filters[:tags]
          return true if tags.empty?

          actual = Legion::Apollo::Helpers::TagNormalizer.parse(tags: row[:tags])
          filters[:tag_match].to_s == 'all' ? (tags - actual).empty? : tags.intersect?(actual)
        end

        def matching_principal?(row, principal)
          return true unless principal

          scope = row[:access_scope] || 'global'
          case principal
          when 0 then scope == 'global'
          else scope != 'private' || row[:identity_principal_id] == principal
          end
        end

        def temporally_valid?(row, as_of)
          return true if as_of.to_s.empty?

          (row[:valid_from].nil? || row[:valid_from] <= as_of) && (row[:valid_to].nil? || row[:valid_to] >= as_of)
        end
      end
    end
  end
end
