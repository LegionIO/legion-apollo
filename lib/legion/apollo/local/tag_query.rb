# frozen_string_literal: true

require 'legion/apollo/local/history_query'
require 'legion/apollo/local/publication_history'

module Legion
  module Apollo
    module Local
      # A tag query bound once to the selected local store.
      class TagQuery
        include Legion::Logging::Helper

        OPTIONS = %i[source_agent source_channel scope order scan_limit exclude_situations publication_target].freeze

        def initialize(tags:, limit: :default, **options)
          @reserved_lookup = Legion::Apollo::Helpers::GaiaState.reserved_tags?(tags: tags)
          @tags = Legion::Apollo::Helpers::TagNormalizer.normalize(tags: Array(tags))
          @history = history_query(limit: limit, options: options)
          @limit = limit
          @rows = selected_rows
        end

        def call(**)
          error = query_error
          return failure(error) if error

          @limit = resolve_limit(@limit)
          result = @history ? @rows.db.transaction { read_history } : result(sql_rows)
          @history && !current? ? failure(:source_changed) : result
        rescue Sequel::Error, IOError, SystemCallError => e
          handle_exception(e, level: :warn, operation: :apollo_scoped_tag_query)
          failure(@history ? :storage_error : e.message)
        end

        private

        def query_error
          return @history ? :storage_error : @binding_error.message if @binding_error

          :not_started unless usable?
        end

        def history_query(limit:, options:)
          supplied = options.slice(*OPTIONS).reject { |key, value| omitted_option?(key, value) }
          Legion::Apollo::Local::HistoryQuery.new(tags: @tags, limit: limit, options: supplied) unless supplied.empty?
        end

        def omitted_option?(key, value)
          key == :exclude_situations ? value == [] : value.nil?
        end

        def selected_rows
          return unless Legion::Apollo::Local.started? && Legion::Data::Local.connection

          Legion::Data::Model::Local::Apollo::Knowledge.on(database: Legion::Data::Local.connection)
        rescue Sequel::Error => e
          handle_exception(e, level: :warn, operation: :apollo_local_db_usable)
          @binding_error = e
          nil
        end

        def resolve_limit(limit)
          return limit unless limit == :default

          value = Legion::Settings[:apollo][:local][:tag_query_limit]
          raise ArgumentError, 'invalid apollo.local.tag_query_limit' unless value.is_a?(Integer) && value >= 0

          value
        end

        def current?
          @rows && Legion::Apollo::Local.started? && @rows.db.equal?(Legion::Data::Local.connection)
        end

        def usable?
          current? && @rows.db.test_connection
        rescue Sequel::Error => e
          handle_exception(e, level: :warn, operation: :apollo_local_db_usable)
          false
        end

        def source_rows
          @now ||= Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
          @history ? @rows.history_rows(**@history.sources, now: @now) : @rows.active(now: @now)
        end

        def sql_rows
          return [] if !@history && @reserved_lookup

          select_rows(source_rows.matching_tags(tags: @tags))
        rescue Sequel::DatabaseError => e
          raise unless usable?

          handle_exception(e, level: :warn, operation: :apollo_query_by_tags_via_sql)
          select_rows(source_rows.matching_tags_ruby(tags: @tags))
        end

        def select_rows(rows)
          return @history.select(rows: rows) if @history

          visible = rows.lazy.reject { |row| Legion::Apollo::Helpers::GaiaState.protected_row?(row: row) }
          @limit.nil? ? visible.to_a : visible.first(@limit)
        end

        def read_history
          rows = sql_rows
          if rows.any? { |row| Legion::Apollo::Helpers::GaiaState.protected_row?(row: row) }
            return failure(:protected_history)
          end

          response = result(rows).merge(complete: true)
          @history.target ? publication_history(response) : response
        end

        def publication_history(response)
          receipts = Legion::Data::Model::Local::Apollo::PublicationReceipt.on(database: @rows.db)
          history = Legion::Apollo::Local::PublicationHistory.new(knowledge: @rows, receipts: receipts,
                                                                  target: @history.target)
          prepared = history.prepare(response: response)
          prepared == :unavailable ? failure(:publication_history_unavailable) : prepared
        rescue Sequel::DatabaseError => e
          handle_exception(e, level: :warn, operation: :apollo_publication_history)
          failure(:publication_history_unavailable)
        end

        def result(rows)
          { success: true, results: rows, count: rows.size }
        end

        def failure(error)
          response = { success: false, error: error }
          @history ? response.merge(results: [], count: 0, complete: false) : response
        end
      end
    end
  end
end
