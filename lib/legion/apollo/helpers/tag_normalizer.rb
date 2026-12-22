# frozen_string_literal: true

require 'legion/logging'
require 'legion/settings'
require 'legion/apollo/settings'

module Legion
  module Apollo
    module Helpers
      # Normalize tags before enforcing the configured limit and storage ceiling.
      module TagNormalizer
        include Legion::Logging::Helper

        module_function

        MAX_TAG_LENGTH = 64

        def normalize(tags:, **)
          return [] unless tags.is_a?(Array)

          tags
            .map { |tag| normalize_one(tag: tag) }
            .compact
            .uniq
            .first([Legion::Settings[:apollo][:max_tags], Legion::Apollo::Settings::MAX_TAGS].min)
        end

        def normalize_one(tag:, **)
          return nil if tag.nil?

          normalized = tag.to_s.scrub('').strip.downcase.gsub(/[^a-z0-9_:-]/, '_').squeeze('_')
          normalized = normalized[0, MAX_TAG_LENGTH] if normalized.length > MAX_TAG_LENGTH
          normalized.empty? ? nil : normalized
        end
      end
    end
  end
end
