# frozen_string_literal: true

Sequel.migration do
  change do
    create_table(:local_knowledge_publication_receipts) do
      primary_key :id
      String :target_sha256, null: false, size: 64
      String :event_id, null: false, size: 64
      String :content_digest, null: false, size: 64
      String :task_scope_sha256, null: false, size: 64
      String :attempt_id, null: false, size: 128
      String :state, null: false
      String :created_at, null: false
      Integer :task_id, null: false
      String :predecessor_event_id, size: 64
      Integer :knowledge_id
      Integer :accepted_sequence
      check(state: %w[pending accepted])
      check(Sequel.|(Sequel.&({ state: 'pending', knowledge_id: nil, accepted_sequence: nil }),
                     Sequel.&({ state: 'accepted' }, Sequel.~(knowledge_id: nil), Sequel.~(accepted_sequence: nil),
                              Sequel[:knowledge_id] >= 1, Sequel[:accepted_sequence] >= 0)))
      unique %i[target_sha256 event_id], name: :idx_local_publication_event
      index %i[target_sha256 state accepted_sequence], name: :idx_local_publication_head
      unique %i[target_sha256 accepted_sequence], name: :idx_local_publication_sequence
    end
  end
end
