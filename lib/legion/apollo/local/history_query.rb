# frozen_string_literal: true

require 'legion/apollo/local/publication_target'

module Legion
  module Apollo
    module Local
      # Validation and window selection for explicit local source history.
      class HistoryQuery
        include Legion::Logging::Helper
        include Legion::Apollo::Local::PublicationValidation

        SCOPE = { access_scope: 'private', latest: true, inferences: false, owner: :none }.freeze

        attr_reader :sources, :target

        def initialize(tags:, limit:, options:, **)
          @tags = tags
          @limit = limit
          @options = options
          @sources = options.slice(:source_agent, :source_channel)
          @exclusions = options.fetch(:exclude_situations, [])
          @scan_limit = options[:scan_limit]
          validate
        end

        def select(rows:, **)
          window = rows.first(@scan_limit || @limit)
          window = window.reject { |row| @exclusions.include?(situation(row)) } unless @exclusions.empty?
          window.first(@limit)
        end

        private

        def validate
          validate_selection
          validate_exclusions
          validate_target if @options.key?(:publication_target)
        end

        def validate_selection
          raise ArgumentError, 'invalid history scope' unless @options[:scope] == SCOPE
          raise ArgumentError, 'invalid history order' unless @options[:order] == :id_desc
          raise ArgumentError, 'invalid history limit' unless valid_limit?
          raise ArgumentError, 'invalid history source' unless valid_sources?
        end

        def valid_sources?
          @sources.values_at(:source_agent, :source_channel).all? { |value| source?(value) }
        end

        def valid_limit?
          @limit.is_a?(Integer) && @limit.positive? && @limit <= 1000
        end

        def validate_exclusions
          raise ArgumentError, 'invalid excluded situations' unless valid_exclusions?

          valid = @exclusions.empty? ? @scan_limit.nil? : @scan_limit.is_a?(Integer) && @scan_limit >= @limit
          raise ArgumentError, 'invalid history scan limit' unless valid
        end

        def valid_exclusions?
          @exclusions.is_a?(Array) && @exclusions.uniq == @exclusions && @exclusions.all? { |s| situation?(s) }
        end

        def situation?(value)
          return false unless value.is_a?(String) && value.bytesize <= 386

          runner, function = value.split('#', 2)
          operation?(runner, function)
        end

        def validate_target
          value = @options[:publication_target]
          case value
          in { runner_class: String, function: String | Symbol, scope_sha256: String, event_id: String, **nil }
            @target = Legion::Apollo::Local::PublicationTarget.new(**@sources, **value)
          else
            raise ArgumentError, 'invalid publication target'
          end
          return if @tags == [] && @limit == 1 && @exclusions.empty? && @scan_limit.nil?

          raise ArgumentError, 'publication preparation requires an unexcluded single-row query'
        end

        def situation(row)
          record = Legion::JSON.load(row[:content])
          record[:situation] if record.is_a?(Hash)
        rescue Legion::JSON::ParseError => e
          handle_exception(e, level: :warn, operation: :apollo_decode_history_content)
          nil
        end
      end
    end
  end
end
