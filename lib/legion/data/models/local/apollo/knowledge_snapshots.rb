# frozen_string_literal: true

module Legion
  module Data
    module Model
      module Local
        module Apollo
          # Existing tracker data operations on one bound dataset.
          module KnowledgeSnapshots
            include Legion::Logging::Helper

            def tracker_snapshots(tags:, **)
              where(source_channel: 'gaia', access_scope: %w[private local]).matching_tags(tags: tags)
            end

            def erase_tracker_snapshots(tags:, **, &owned)
              db.transaction(mode: :immediate, savepoint: true, rollback: :reraise) do
                rows = tracker_snapshots(tags: tags).all
                raise Sequel::Error, 'invalid tracker scope' unless rows.all? { |row| tracker_snapshot?(row) }

                ids = rows.filter_map { |row| row[:id] if erasable_snapshot?(row) && owned.call(row) }
                erase_snapshot_rows(ids)
              end
            end

            def tracker_snapshot?(row)
              tags = Legion::JSON.load(row[:tags])
              Legion::Apollo::Helpers::GaiaState.scoped_tags?(tags: tags) &&
                tags.one?(Legion::Apollo::Helpers::GaiaState::OWNER_TAG)
            end

            private

            def erasable_snapshot?(row)
              !Legion::JSON.load(row[:tags]).include?('gaia_lifecycle')
            end

            def erase_snapshot_rows(ids)
              return 0 if ids.empty?

              Legion::Data::Model::Local::Apollo::KnowledgeFts.on(database: db).where(rowid: ids).delete
              Legion::Data::Model::Local::Apollo::SourceLink.on(database: db).where(entry_id: ids).delete
              count = where(id: ids).delete
              raise Sequel::Error, 'incomplete tracker erasure' unless count == ids.size

              count
            end
          end
        end
      end
    end
  end
end
