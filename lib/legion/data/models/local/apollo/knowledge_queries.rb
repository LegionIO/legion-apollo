# frozen_string_literal: true

module Legion
  module Data
    module Model
      module Local
        module Apollo
          # Queries on the selected local knowledge dataset.
          module KnowledgeQueries
            include Legion::Logging::Helper

            def active(now:, as_of: nil, **)
              rows = where { expires_at > now }
              return rows unless as_of

              rows.where { (valid_from =~ nil) | (valid_from <= as_of) }
                  .where { (valid_to =~ nil) | (valid_to >= as_of) }
            end

            def matching_tags(tags:, **)
              tags.reduce(self) do |rows, tag|
                rows.where(Sequel.lit('EXISTS (SELECT 1 FROM json_each(?) WHERE value = ?)', Sequel.identifier(:tags),
                                      tag))
              end
            end

            def matching_tags_ruby(tags:, **)
              lazy.select do |row|
                actual = Legion::Apollo::Helpers::TagNormalizer.parse(tags: row[:tags])
                tags.all? { |tag| actual.include?(tag) }
              end
            end

            def full_text(terms:, **)
              index = Legion::Data::Model::Local::Apollo::KnowledgeFts.table_name
              join(index, rowid: :id).select_all(Legion::Data::Model::Local::Apollo::Knowledge.table_name)
                                     .where(Sequel.lit('? MATCH ?', Sequel.identifier(index), terms))
                                     .order(Sequel.qualify(index, :rank))
            end

            def history_rows(source_agent:, source_channel:, now: nil, after_id: nil, **)
              rows = where(source_agent: source_agent, source_channel: source_channel, access_scope: 'private',
                           is_latest: true, is_inference: false, identity_principal_id: nil, identity_id: nil,
                           identity_canonical_name: nil)
              rows = rows.active(now: now) if now
              rows = rows.where(Sequel[:id] > after_id) if after_id
              rows.order(Sequel.desc(:id))
            end
          end
        end
      end
    end
  end
end
