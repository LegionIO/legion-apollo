# frozen_string_literal: true

Sequel.migration do
  change do
    add_index :local_knowledge_publication_receipts, :event_id, name: :idx_local_publication_event_id
  end
end
