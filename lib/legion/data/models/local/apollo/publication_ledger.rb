# frozen_string_literal: true

module Legion
  module Data
    module Model
      module Local
        module Apollo
          # Receipt heads, transitions and stable replay projections.
          module PublicationLedger
            include Legion::Logging::Helper

            def accepted_head(target_sha256:, **)
              where(target_sha256: target_sha256, state: 'accepted').order(Sequel.desc(:accepted_sequence)).first
            end

            def event(event_id:, **)
              first(event_id: event_id)
            end

            def pending(attributes:, **)
              insert(attributes.merge(state: 'pending', created_at: Time.now.utc.iso8601(3)))
            end

            def accept(id:, knowledge_id:, sequence:, **)
              where(id: id).update(state: 'accepted', knowledge_id: knowledge_id, accepted_sequence: sequence)
            end

            def import_legacy(projection:, target_sha256:, knowledge_id:, **)
              task = projection[:task_reference]
              attributes = { target_sha256: target_sha256, event_id: projection[:event_id],
                             content_digest: projection[:content_digest], task_id: task[:task_id],
                             attempt_id: task[:attempt_id], task_scope_sha256: task[:scope_sha256] }
              id = insert(attributes.merge(state: 'accepted', knowledge_id: knowledge_id, accepted_sequence: 0,
                                           created_at: Time.now.utc.iso8601(3)))
              first(id: id)
            end

            def head_projection(receipt:, **)
              return unless receipt

              { event_id: receipt[:event_id], task_reference: task_reference(receipt),
                    content_digest: receipt[:content_digest] }
            end

            def event_projection(receipt:, **)
              return unless receipt

              head_projection(receipt: receipt).merge(receipt.slice(:state, :predecessor_event_id, :knowledge_id))
            end

            def acknowledgment(receipt:, head:, **)
              status = head[:event_id] == receipt[:event_id] ? :accepted : :superseded
              { success: true, mode: :deduplicated, id: receipt[:knowledge_id], publication_status: status }
            end

            def predecessor_error(head:, predecessor:, legacy:, **)
              return :publication_predecessor_unavailable if predecessor && !first(event_id: predecessor,
                                                                                   state:    'accepted')
              unless head ? head[:event_id] == predecessor : predecessor.nil? && legacy.nil?
                return :publication_predecessor_mismatch
              end

              nil
            end

            private

            def task_reference(receipt)
              { task_id: receipt[:task_id], attempt_id: receipt[:attempt_id],
            scope_sha256: receipt[:task_scope_sha256] }
            end
          end
        end
      end
    end
  end
end
