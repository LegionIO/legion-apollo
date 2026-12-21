# frozen_string_literal: true

require 'legion/json'
require 'legion/logging'
require 'legion/apollo/helpers/tag_normalizer'

module Legion
  module Apollo
    module Helpers
      # Private tracker state shares the legacy SQLite table with general knowledge.
      # Match both the local tag spelling and the older shared-store normalization.
      module GaiaState
        # A cloned parser or database error retains its payload and causes.
        # Build fresh diagnostics from the class name and the trusted rescue site.
        class PrivateError < StandardError
          include Legion::Logging::Helper

          def initialize(error_class:, **)
            super("Apollo operation failed (#{error_class})")
            frame = caller_locations(1, 1).first
            set_backtrace(["#{File.basename(frame.path)}:#{frame.lineno}:in '#{frame.base_label}'"])
          end
        end

        MAX_ENVELOPE_DEPTH = 100
        RESERVED = %w[selfknowledge gaialifecycle gaiacalibration gaiastate gaiaprivate
                      responseattribution bondevidence partner partnerinteraction
                      partnermodel partnerprofile partnerpreference].freeze
        GROUPS = {
          'bond'         => %w[attachment calibration communicationpattern relationshiparc gaia].freeze,
          'theoryofmind' => %w[agentmodel].freeze,
          'socialgraph'  => %w[reputation].freeze,
          'trust'        => %w[trustentry].freeze
        }.freeze
        AGENT_TAG = /\Aa:[0-9a-f]{62}\z/
        OWNER_TAG = /\Ai:[0-9a-f]{62}\z/

        class << self
          include Legion::Logging::Helper

          def restricted?(payload:, **)
            private_layer?(value: payload, remaining: Legion::Apollo::Helpers::GaiaState::MAX_ENVELOPE_DEPTH)
          end

          def reserved_tags?(tags:, **)
            keys = Array(tags).map { |tag| tag.to_s.scrub('').downcase.gsub(/[^a-z0-9:]/, '') }
            return true if keys.intersect?(Legion::Apollo::Helpers::GaiaState::RESERVED)
            return true if keys.any? { |tag| identity_tag?(tag: tag) }

            Legion::Apollo::Helpers::GaiaState::GROUPS.any? do |name, values|
              keys.include?(name) && keys.intersect?(values)
            end
          end

          def protected_row?(row:, **)
            tags = row[:tags] || row['tags']
            tags = Legion::JSON.load(tags) if tags.is_a?(String) && !tags.empty?
            return true unless tags.nil? || tags.is_a?(Array)

            restricted?(payload: row.merge(tags: tags))
          rescue Legion::JSON::ParseError => e
            failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
            handle_exception(failure, level: :warn, operation: :apollo_invalid_visibility_tags)
            true
          end

          # Only the in-process GAIA writer can persist snapshots. Never truncate
          # or rewrite a scope tag to fit the caller's ordinary knowledge tag cap.
          def snapshot?(tags:, source_channel:, access_scope:, **)
            return false unless source_channel.to_s == 'gaia' && %w[private local].include?(access_scope.to_s)
            return false unless canonical_tags?(tags: tags)
            return reserved_tags?(tags: tags) if tags.grep(/\Aa:/).empty?

            scoped_tags?(tags: tags) && tags.one?(Legion::Apollo::Helpers::GaiaState::OWNER_TAG)
          end

          def scoped_tags?(tags:, **)
            return false unless canonical_tags?(tags: tags)
            return false unless valid_partition?(tags: tags)

            reserved_tags?(tags: tags.reject { |tag| tag.start_with?('a:', 'i:') })
          end

          def owner_pair?(tags:, **)
            canonical_tags?(tags: tags) && tags.size == 2 &&
              tags.one?(Legion::Apollo::Helpers::GaiaState::AGENT_TAG) &&
              tags.one?(Legion::Apollo::Helpers::GaiaState::OWNER_TAG)
          end

          def check_publication!(payload:, **)
            data = payload.is_a?(String) ? Legion::JSON.load(payload) : payload
            raise ArgumentError, 'Apollo publication requires a JSON object' unless data.is_a?(Hash)
            raise ArgumentError, 'private_gaia_state' if restricted?(payload: data)

            data
          end

          private

          # Evidence can arrive inside matches, content blocks or nested metadata.
          # Fail closed when a cyclic or deeply nested value cannot be fully checked.
          def private_layer?(value:, remaining:)
            children = case value
                       when Hash
                         return true if marked?(payload: value)

                         value.each_value
                       when Array then value
                       else return false
                       end
            return true unless remaining.positive?

            children.any? { |child| private_layer?(value: child, remaining: remaining - 1) }
          end

          def marked?(payload:)
            return true if payload.values_at(:gaia_private, 'gaia_private', :incognito, 'incognito').include?(true)
            return true if private_origin?(payload: payload)

            reserved_tags?(tags: Array(payload[:tags]) + Array(payload['tags']))
          end

          def private_origin?(payload:)
            scopes = [payload[:access_scope], payload['access_scope']].compact.map { |scope| scope.to_s.strip.downcase }
            return true if scopes.include?('local')
            return false unless scopes.intersect?(%w[private team])

            [payload[:source_channel], payload['source_channel']].any? { |source| source.to_s.strip.downcase == 'gaia' }
          end

          def identity_tag?(tag:)
            # The old shared-store normalizer removed colons from digest tags.
            tag.start_with?('partner:', 'owner:', 'gaia:') || tag.match?(/\A[ai](?::[0-9a-f]{62}|[0-9a-f]{62}\z)/)
          end

          def canonical_tags?(tags:)
            return false unless tags.is_a?(Array) && tags.size <= Legion::Apollo::Helpers::TagNormalizer::MAX_TAGS

            tags.all? do |tag|
              tag.is_a?(String) && tag.ascii_only? &&
                tag == Legion::Apollo::Helpers::TagNormalizer.normalize_one(tag: tag)
            end
          end

          def valid_partition?(tags:)
            agents = tags.grep(/\Aa:/)
            owners = tags.grep(/\Ai:/)
            agents.one? && agents.all?(Legion::Apollo::Helpers::GaiaState::AGENT_TAG) &&
              owners.size <= 1 && owners.all?(Legion::Apollo::Helpers::GaiaState::OWNER_TAG)
          end
        end
      end
    end
  end
end
