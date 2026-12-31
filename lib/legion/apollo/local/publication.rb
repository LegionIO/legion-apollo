# frozen_string_literal: true

require 'legion/apollo/local/publication_event'
require 'legion/apollo/local/publication_history'

module Legion
  module Apollo
    module Local
      # Conditional local publication bound to one selected store.
      class Publication
        include Legion::Logging::Helper
        include Legion::Apollo::Helpers::Input
        include Legion::Apollo::Local::Columns

        def initialize(content:, tags:, options:, publication:, **)
          @event = Legion::Apollo::Local::PublicationEvent.new(content: content, options: options,
                                                               publication: publication)
          raise ArgumentError, 'protected publication' if Legion::Apollo::Helpers::GaiaState.reserved_tags?(tags: tags)

          @tags = Legion::Apollo::Helpers::TagNormalizer.normalize(tags: Array(tags))
          return unless Legion::Apollo::Local.started?

          bind_store
        end

        def call(**)
          return failure(:publication_storage_error) unless current?

          result = Legion::Apollo::Local::WRITE_MUTEX.synchronize { commit }
          current? ? result : failure(:publication_storage_error)
        rescue ArgumentError
          raise
        rescue Sequel::Error, IOError, SystemCallError => e
          handle_exception(e, level: :warn, operation: :apollo_publication_ingest)
          failure(:publication_storage_error)
        end

        private

        def bind_store
          @row = publication_columns
          @knowledge = Legion::Data::Model::Local::Apollo::Knowledge.on(database: Legion::Data::Local.connection)
          @receipts = Legion::Data::Model::Local::Apollo::PublicationReceipt.on(database: @knowledge.db)
          @target_rows = @receipts.where(target_sha256: @event.target.sha256)
        end

        def publication_columns
          content = @event.content
          values = build_ingest_row(
            content: content, raw_content: content, hash: content_hash(content), tags: @tags, **@event.options
          )
          values.merge(expires_at: @event.options[:expires_at] || compute_expires_at)
        end

        def current?
          @knowledge && Legion::Apollo::Local.started? && @knowledge.db.equal?(Legion::Data::Local.connection)
        end

        def commit
          return failure(:publication_storage_error) unless current?

          @knowledge.db.transaction(mode: :immediate) do
            result = write
            raise Sequel::DatabaseConnectionError, 'publication source changed' unless current?

            result
          end
        end

        def write
          existing = @receipts.event(event_id: @event.receipt[:event_id])
          return failure(:conflicting_publication) if existing && !same_receipt?(existing)

          @head = @receipts.accepted_head(target_sha256: @event.target.sha256)
          return @receipts.acknowledgment(receipt: existing, head: @head) if existing&.[](:state) == 'accepted'

          prepare(existing)
        end

        def same_receipt?(existing)
          @event.attributes.all? { |key, value| existing[key] == value }
        end

        def prepare(existing)
          legacy = Legion::Apollo::Local::PublicationHistory.new(knowledge: @knowledge, receipts: @receipts,
                                                                 target: @event.target, head: @head).call
          return failure(:publication_history_unavailable) if legacy == :unavailable

          @head ||= import_predecessor(legacy)
          id = existing ? existing[:id] : @receipts.pending(attributes: @event.attributes)
          error = @target_rows.predecessor_error(head: @head, predecessor: @event.receipt[:predecessor_event_id],
                                                 legacy: legacy)
          error ? failure(error) : append(id)
        end

        def import_predecessor(legacy)
          return unless legacy && legacy[:projection][:event_id] == @event.receipt[:predecessor_event_id]

          @receipts.import_legacy(projection: legacy[:projection], knowledge_id: legacy[:row][:id],
                                  target_sha256: @event.target.sha256)
        end

        def append(receipt_id)
          return failure(:conflicting_publication) if @knowledge.first(content_hash: @row[:content_hash])

          id = @knowledge.insert_indexed(row: @row)
          @knowledge.source_link(entry_id: id, options: @event.options)
          @receipts.accept(id: receipt_id, knowledge_id: id, sequence: @head ? @head[:accepted_sequence] + 1 : 0)
          { success: true, mode: :local, id: id, publication_status: :accepted }
        end

        def failure(error)
          { success: false, error: error, publication_status: :unresolved }
        end
      end
    end
  end
end
