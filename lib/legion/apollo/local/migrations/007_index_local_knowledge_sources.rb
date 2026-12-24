# frozen_string_literal: true

Sequel.migration do
  up do
    # SQLite stores the row ID after these equality keys, so newest-first
    # reads can stop at their limit without sorting the entire local store.
    identified = Sequel.&(Sequel.~(source_channel: nil), Sequel.~(source_agent: nil))
    add_index(:local_knowledge, %i[source_channel source_agent is_inference],
              name: :idx_local_knowledge_source, where: identified)
  end

  down do
    drop_index(:local_knowledge, %i[source_channel source_agent is_inference], name: :idx_local_knowledge_source)
  end
end
