# frozen_string_literal: true

module Legion
  module Data
    module Model
      module Local
        module Apollo
          # Atomic indexed writes and ordinary duplicate retention.
          module KnowledgePersistence
            include Legion::Logging::Helper

            def insert_entry(row:, options: {}, **)
              db.transaction do
                id = insert_indexed(row: row)
                record_source(entry_id: id, options: options)
                supersede_parent(id: options[:parent_knowledge_id])
                id
              end
            end

            def insert_indexed(row:, **)
              id = insert(row)
              full_text_index.insert(rowid: id, content: row[:content], tags: row[:tags])
              id
            end

            def replace_entry(id:, values:, **)
              db.transaction(mode: :immediate) do
                full_text_index.where(rowid: id).delete
                where(id: id).update(values)
                full_text_index.insert(rowid: id, content: values[:content], tags: values[:tags])
              end
            end

            def duplicate_entry(hash:, expires_at:, now:, **)
              entry = where(content_hash: hash)
              existing = entry.select(:expires_at).first
              return unless existing

              if existing[:expires_at] && existing[:expires_at] <= now
                entry.where(Sequel[:expires_at] <= now).update(expires_at: expires_at, updated_at: now)
              end
              { success: true, mode: :deduplicated }
            end

            def source_link(entry_id:, options:, **)
              return unless options[:source_uri]

              Legion::Data::Model::Local::Apollo::SourceLink.on(database: db).record(entry_id: entry_id,
                                                                                     options:  options)
            end

            def full_text_index(**)
              Legion::Data::Model::Local::Apollo::KnowledgeFts.on(database: db)
            end

            private

            def record_source(entry_id:, options:)
              source_link(entry_id: entry_id, options: options)
            rescue Sequel::Error => e
              failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
              model.handle_exception(failure, level: :warn, operation: :apollo_create_source_link)
            end

            def supersede_parent(id:)
              where(id: id).update(is_latest: false) if id
            rescue Sequel::Error => e
              failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
              model.handle_exception(failure, level: :warn, operation: :apollo_supersede_parent)
            end
          end
        end
      end
    end
  end
end
