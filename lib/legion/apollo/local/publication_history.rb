# frozen_string_literal: true

require 'legion/apollo/local/publication_validation'

module Legion
  module Apollo
    module Local
      # Legacy predecessor verification and post-head append detection.
      class PublicationHistory
        include Legion::Logging::Helper
        include Legion::Apollo::Local::PublicationValidation

        def initialize(knowledge:, receipts:, target:, head: nil, **)
          @knowledge = knowledge
          @receipts = receipts
          @target = target
          @head = head
        end

        def call(**)
          newest = nil
          candidates.each do |row|
            entry = legacy(row)
            next unless entry
            return :unavailable if invalid_legacy?(newest, entry)

            newest ||= entry
          end
          cross_target?(newest) ? :unavailable : newest
        end

        def prepare(response:, **)
          @head = @receipts.accepted_head(target_sha256: @target.sha256)
          legacy = call
          return :unavailable if legacy == :unavailable

          projection = @receipts.head_projection(receipt: @head) || legacy&.fetch(:projection)&.merge(legacy: true)
          event = @receipts.where(target_sha256: @target.sha256).event(event_id: @target.event_id)
          response.merge(publication_head: projection, publication_receipt: @receipts.event_projection(receipt: event))
        end

        private

        def candidates
          @knowledge.history_rows(**@target.attributes, after_id: @head&.[](:knowledge_id))
        end

        def legacy(row)
          record = Legion::JSON.load(row[:content])
          return :unavailable unless record.is_a?(Hash) && record[:situation].is_a?(String)

          runner, function = record[:situation].split('#', 2)
          return :unavailable unless operation?(runner, function)
          return unless matching_operation?(runner, function)

          legacy_projection(row, record)
        rescue Legion::JSON::ParseError => e
          handle_exception(e, level: :warn, operation: :apollo_decode_history_content)
          :unavailable
        end

        def matching_operation?(runner, function)
          runner.delete_prefix('::') == @target.attributes[:runner_class].delete_prefix('::') &&
            function == @target.attributes[:function].to_s
        end

        def legacy_projection(row, record)
          return :unavailable unless task_reference?(record[:task_reference])
          return unless record[:task_reference][:scope_sha256] == @target.attributes[:scope_sha256]
          return :unavailable if Legion::Apollo::Helpers::GaiaState.protected_row?(row: row)
          return :unavailable unless technical_record?(record)

          { row: row, projection: { event_id: record[:event_id], task_reference: record[:task_reference],
                                   content_digest: Digest::SHA256.hexdigest(row[:content]) } }
        end

        def technical_record?(record)
          digest?(record[:event_id]) && record[:source_agent] == @target.attributes[:source_agent] &&
            record[:evidence] == 'technical_execution' && %w[success failure].include?(record[:outcome])
        end

        def invalid_legacy?(newest, entry)
          entry == :unavailable || !@head.nil? || conflicting?(newest, entry)
        end

        def conflicting?(newest, entry)
          return false unless newest

          newest[:projection][:event_id] == entry[:projection][:event_id] &&
            newest[:projection] != entry[:projection]
        end

        def cross_target?(entry)
          entry && @receipts.where(event_id: entry[:projection][:event_id]).exclude(target_sha256: @target.sha256).any?
        end
      end
    end
  end
end
