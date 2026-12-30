# frozen_string_literal: true

module Legion
  module Apollo
    module Local
      # Promotion and lineage access through existing Apollo operations.
      module Promotion
        include Legion::Logging::Helper

        def promote_to_global(tags:, min_confidence: nil, **)
          return not_started_error unless local_db_usable?

          entries = query_by_tags(tags: Array(tags))
          return entries unless entries[:success]

          threshold = min_confidence || Legion::Settings[:apollo][:local][:promotion_min_confidence]
          promoted = promote_entries(entries[:results], threshold)
          log.info { "Legion::Apollo::Local promote_to_global completed promoted=#{promoted}" }
          { success: true, promoted: promoted }
        rescue Sequel::Error, IOError, SystemCallError => e
          handle_exception(e, level: :error, operation: 'apollo.local.promote_to_global')
          { success: false, error: e.message }
        end

        def version_chain(entry_id:, max_depth: nil, **)
          return not_started_error unless started?

          max_depth ||= Legion::Settings[:apollo][:versioning][:max_chain_depth]
          chain = version_rows(entry_id: entry_id, max_depth: max_depth)
          { success: true, chain: chain, count: chain.size }
        rescue Sequel::Error => e
          handle_exception(e, level: :error, operation: 'apollo.local.version_chain', entry_id: entry_id)
          { success: false, error: e.message }
        end

        def source_links_for(entry_id:, **)
          return not_started_error unless started?
          return { success: true, links: [], count: 0 } if protected_parent?(parent_id: entry_id)

          links = Legion::Data::Model::Local::Apollo::SourceLink.on(database: Legion::Data::Local.connection)
                                                                .where(entry_id: entry_id).all
          { success: true, links: links, count: links.size }
        rescue Sequel::Error => e
          handle_exception(e, level: :error, operation: 'apollo.local.source_links_for', entry_id: entry_id)
          { success: false, error: e.message }
        end

        private

        def promote_entries(entries, threshold)
          eligible = entries.select { |entry| promotion_eligible?(entry, threshold) }
          return 0 if eligible.empty?

          hostname = promotion_hostname
          eligible.count { |entry| Legion::Apollo.ingest(**promotion_columns(entry, hostname))[:success] }
        end

        def promotion_eligible?(entry, threshold)
          entry[:access_scope].to_s == 'global' && entry[:confidence].to_f >= threshold &&
            !Legion::Apollo::Helpers::GaiaState.protected_row?(row: entry)
        end

        def promotion_columns(entry, hostname)
          entry.slice(:content, :valid_from, :valid_to, :confidence, :source_agent).merge(
            raw_content: entry[:raw_content] || entry[:content],
            tags: Legion::Apollo::Helpers::TagNormalizer.parse(tags: entry[:tags]) + ['promoted_from_local'],
            source_channel: 'local_promotion', submitted_by: "node:#{hostname}", scope: :global
          )
        end

        def promotion_hostname
          ::Socket.gethostname
        rescue SocketError, SystemCallError => e
          handle_exception(e, level: :warn, operation: 'apollo.local.resolve_hostname')
          'unknown'
        end

        def version_rows(entry_id:, max_depth:)
          chain = []
          seen = Set.new
          max_depth.times do
            break unless entry_id && seen.add?(entry_id)

            row = visible_entry(id: entry_id)
            break unless row

            chain << row
            entry_id = row[:parent_knowledge_id]
          end
          chain
        end

        def visible_entry(id:)
          row = Legion::Data::Model::Local::Apollo::Knowledge.on(database: Legion::Data::Local.connection)
                                                             .first(id: id)
          row unless row && Legion::Apollo::Helpers::GaiaState.protected_row?(row: row)
        end
      end
    end
  end
end
