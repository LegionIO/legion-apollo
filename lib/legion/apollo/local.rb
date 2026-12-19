# frozen_string_literal: true

require 'digest'
require 'legion/logging'
require 'legion/apollo/helpers/gaia_state'
require 'legion/apollo/local/reference'
require 'legion/apollo/settings'
require 'legion/settings'
require 'socket'
require 'time'
require 'legion/apollo/local/graph'
require 'legion/apollo/helpers/confidence'
require 'legion/apollo/helpers/similarity'
require 'legion/apollo/helpers/tag_normalizer'

module Legion
  module Apollo
    # Node-local knowledge store backed by SQLite + FTS5.
    # Mirrors Legion::Apollo's public API but stores locally.
    module Local # rubocop:disable Metrics/ModuleLength
      MIGRATION_PATH = File.expand_path('local/migrations', __dir__).freeze
      LIFECYCLE_MUTEX = Mutex.new
      WRITE_MUTEX = Mutex.new

      class << self # rubocop:disable Metrics/ClassLength
        include Legion::Logging::Helper

        def start(**)
          Legion::Apollo::Local::LIFECYCLE_MUTEX.synchronize do
            start_without_lock
          rescue FrozenError
            raise
          rescue IOError, SystemCallError, RuntimeError, Legion::JSON::ParseError => e
            failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
            handle_exception(failure, level: :error, operation: 'apollo.local.start')
            @started = false
          end
        end

        def shutdown(**)
          Legion::Apollo::Local::LIFECYCLE_MUTEX.synchronize do
            @started = false
            log.info 'Legion::Apollo::Local shutdown'
          rescue FrozenError
            raise
          rescue IOError, SystemCallError, RuntimeError => e
            failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
            handle_exception(failure, level: :warn, operation: 'apollo.local.shutdown')
          end
        end

        def started?
          @started == true
        end

        def ingest(content:, tags: [], access_scope: 'global', **opts) # rubocop:disable Metrics/MethodLength,Metrics/AbcSize
          return not_started_error unless started?
          return private_state_error if private_write?(content: content, tags: tags, access_scope: access_scope,
                                                       options: opts)
          return private_state_error if protected_parent?(parent_id: opts[:parent_knowledge_id])

          tags = normalize_tags_input(tags)
          return private_state_error if Legion::Apollo::Helpers::GaiaState.reserved_tags?(tags: tags)

          content = normalize_text_input(content)
          hash = content_hash(content)
          duplicate = Legion::Apollo::Local::WRITE_MUTEX.synchronize { deduplicated_ingest(hash, expires_at: opts[:expires_at]) }
          return duplicate if duplicate

          embedding_fields = embedding_columns(content: content, options: opts)
          Legion::Apollo::Local::WRITE_MUTEX.synchronize do
            ingest_without_lock(content: content, tags: tags, embedding_fields: embedding_fields,
                                **inject_identity_context(opts).merge(access_scope: access_scope))
          end
        rescue FrozenError
          raise
        rescue Sequel::Error, IOError, SystemCallError, RuntimeError, Legion::JSON::ParseError => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :error, operation: 'apollo.local.ingest', tag_count: Array(tags).size)
          { success: false, error: e.message }
        end

        def write_entry(content:, tags: [], access_scope: 'global', **opts)
          return not_started_error unless started?
          return private_state_error if protected_parent?(parent_id: opts[:parent_knowledge_id])

          snapshot = private_write?(content: content, tags: tags, access_scope: access_scope, options: opts)
          sorted = entry_tags(tags: tags, snapshot: snapshot, source: opts[:source_channel], scope: access_scope)
          return private_state_error unless sorted

          opts = inject_identity_context(opts) unless snapshot
          persist_entry(content: normalize_text_input(content), tags: sorted, snapshot: snapshot,
                        options: opts.merge(access_scope: access_scope.to_s))
        end

        # Existing knowledge clients still call this name for exact-tag updates.
        alias upsert write_entry

        def query(text:, limit: nil, min_confidence: nil, tags: nil, requesting_principal_id: nil, **opts) # rubocop:disable Metrics/MethodLength,Metrics/AbcSize,Metrics/ParameterLists
          return not_started_error unless started?
          if Legion::Apollo::Helpers::GaiaState.restricted?(payload: opts.merge(tags: tags, text: text))
            return { success: true, results: [], count: 0, mode: :local, tier: opts[:tier] }
          end

          text = normalize_text_input(text)
          tags = normalize_tags_input(tags)
          limit ||= Legion::Settings[:apollo][:local][:default_limit]
          min_confidence ||= Legion::Settings[:apollo][:local][:min_confidence]
          multiplier = Legion::Settings[:apollo][:local][:fts_candidate_multiplier]
          as_of = normalize_temporal_value(opts[:as_of])
          log.info do
            "Legion::Apollo::Local query executing text_length=#{text.to_s.length} " \
              "limit=#{limit} min_confidence=#{min_confidence} tag_count=#{Array(tags).size}"
          end
          log.debug { "Legion::Apollo::Local query limit=#{limit} min_confidence=#{min_confidence} tags=#{tags.size}" }

          include_inferences = opts.fetch(:include_inferences, true)
          include_history = opts.fetch(:include_history, false)
          candidates = fts_search(text, as_of: as_of) do |dataset|
            filter_candidates(dataset.lazy, min_confidence: min_confidence, tags: tags,
                                            options: { include_inferences: include_inferences,
                                                       include_history: include_history, as_of: as_of,
                                                       requesting_principal_id: requesting_principal_id })
              .take(limit * multiplier).force
          end
          ranked_results(text: text, candidates: candidates, limit: limit, tier: opts[:tier])
        rescue Sequel::Error => e
          handle_exception(
            e,
            level:          :error,
            operation:      'apollo.local.query',
            limit:          limit,
            min_confidence: min_confidence,
            tag_count:      Array(tags).size
          )
          { success: false, error: e.message }
        end

        def retrieve(text:, limit: nil, **)
          query(text: text, limit: limit, **)
        end

        def graph
          Legion::Apollo::Local::Graph
        end

        def reset!
          LIFECYCLE_MUTEX.synchronize do
            @started = false
          end
        end

        # An explicit nil requests every visible match. Only an omitted limit uses the setting.
        def query_by_tags(tags:, limit: :default, **) # rubocop:disable Metrics/MethodLength
          connection = local_db_connection
          return { success: false, error: :not_started } unless local_db_usable?(connection)
          if Legion::Apollo::Helpers::GaiaState.reserved_tags?(tags: tags)
            return { success: true, results: [], count: 0 }
          end

          if limit == :default
            limit = Legion::Settings[:apollo][:local][:tag_query_limit]
            raise ArgumentError, 'invalid apollo.local.tag_query_limit' unless limit.is_a?(Integer) && limit >= 0
          end

          tags = normalize_tags_input(tags)
          results = query_by_tags_via_sql(connection: connection, tags: tags, limit: limit)
          tag_query_result(tags: tags, results: results)
        rescue Sequel::Error => e
          handle_exception(
            e,
            level:     :error,
            operation: 'apollo.local.query_by_tags',
            tag_count: tags.size,
            limit:     limit
          )
          { success: false, error: e.message }
        end

        # In-process recovery only. Lifecycle barriers must survive the ordinary
        # knowledge TTL. Require the entire partition selector, including owner
        # when supplied, before returning any rows. No transport or HTTP route.
        def gaia_entries(tags:, **)
          connection = local_db_connection
          return not_started_error unless local_db_usable?(connection)
          return private_state_error unless Legion::Apollo::Helpers::GaiaState.scoped_tags?(tags: tags)

          results = snapshot_rows(connection: connection, tags: tags)
          return gaia_storage_error unless results.all? { |row| scoped_snapshot?(row: row) }

          { success: true, results: results, count: results.size }
        rescue Sequel::Error, Legion::JSON::ParseError => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_gaia_entries)
          gaia_storage_error
        end

        def promote_to_global(tags:, min_confidence: nil, **) # rubocop:disable Metrics/MethodLength,Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
          return { success: false, error: :not_started } unless local_db_usable?(local_db_connection)

          min_confidence ||= Legion::Settings[:apollo][:local][:promotion_min_confidence]
          tags = Array(tags)
          entries = query_by_tags(tags: tags)
          return entries unless entries[:success]

          unless entries[:results]&.any?
            log.info { "Legion::Apollo::Local promote_to_global skipped tag_count=#{tags.size} reason=no_entries" }
            return { success: true, promoted: 0 }
          end

          promoted = 0
          entries[:results].each do |entry|
            next unless entry[:access_scope].to_s == 'global'
            next if Legion::Apollo::Helpers::GaiaState.protected_row?(row: entry)
            next if entry[:confidence].to_f < min_confidence

            entry_tags = parse_tags(entry[:tags])
            hostname = begin
              ::Socket.gethostname
            rescue SocketError, SystemCallError => e
              handle_exception(e, level: :warn, operation: 'apollo.local.resolve_hostname')
              'unknown'
            end
            result = Legion::Apollo.ingest(
              content:        entry[:content],
              raw_content:    entry[:raw_content] || entry[:content],
              valid_from:     entry[:valid_from],
              valid_to:       entry[:valid_to],
              tags:           entry_tags + ['promoted_from_local'],
              source_channel: 'local_promotion',
              submitted_by:   "node:#{hostname}",
              confidence:     entry[:confidence],
              scope:          :global
            )
            promoted += 1 if result[:success]
          end

          log.info { "Legion::Apollo::Local promote_to_global completed promoted=#{promoted} tag_count=#{tags.size}" }
          { success: true, promoted: promoted }
        rescue Sequel::Error, IOError, SystemCallError => e
          handle_exception(
            e,
            level:          :error,
            operation:      'apollo.local.promote_to_global',
            tag_count:      tags.size,
            min_confidence: min_confidence
          )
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

          links = db[:local_source_links].where(entry_id: entry_id).all
          { success: true, links: links, count: links.size }
        rescue Sequel::Error => e
          handle_exception(e, level: :error, operation: 'apollo.local.source_links_for', entry_id: entry_id)
          { success: false, error: e.message }
        end

        private

        def ranked_results(text:, candidates:, limit:, tier:)
          candidates = cosine_rerank(text: text, candidates: candidates) if candidates.any?
          results = candidates.first(limit)
          results = results.map { |row| project_tier(row, tier) } if tier

          log.info { "Legion::Apollo::Local query completed count=#{results.size}" }
          { success: true, results: results, count: results.size, mode: :local, tier: tier }
        end

        def snapshot_rows(connection:, tags:)
          rows = connection[:local_knowledge].where(source_channel: 'gaia', access_scope: %w[private local])
          matching_tags(dataset: rows, tags: tags).all
        end

        def scoped_snapshot?(row:)
          tags = Legion::JSON.load(row[:tags])
          Legion::Apollo::Helpers::GaiaState.scoped_tags?(tags: tags) &&
            tags.one?(Legion::Apollo::Helpers::GaiaState::OWNER_TAG)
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
          row = db[:local_knowledge].where(id: id).first
          row unless row && Legion::Apollo::Helpers::GaiaState.protected_row?(row: row)
        end

        def private_write?(content:, tags:, access_scope:, options:)
          input = options.merge(content: content, tags: tags, access_scope: access_scope)
          Legion::Apollo::Helpers::GaiaState.restricted?(payload: input)
        end

        def protected_parent?(parent_id:)
          return false unless parent_id

          row = db[:local_knowledge].where(id: parent_id).first
          row && Legion::Apollo::Helpers::GaiaState.protected_row?(row: row)
        end

        def private_state_error
          { success: false, error: :private_gaia_state }
        end

        def gaia_storage_error
          { success: false, error: :gaia_storage_unavailable }
        end

        def persist_entry(content:, tags:, snapshot:, options:)
          duplicate = check_upsert_duplicate(content: content, tags: tags, options: options)
          return duplicate if duplicate

          fields = embedding_columns(content: content, options: options, snapshot: snapshot)
          persist_upsert(content: content, tags: tags, options: options, fields: fields, snapshot: snapshot)
        rescue Sequel::Error, IOError, SystemCallError, Legion::JSON::ParseError => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_local_write_entry, tag_count: tags.size)
          snapshot ? gaia_storage_error : { success: false, error: e.message }
        end

        def entry_tags(tags:, snapshot:, source:, scope:)
          unless snapshot
            normalized = normalize_tags_input(tags)
            return normalized.sort unless Legion::Apollo::Helpers::GaiaState.reserved_tags?(tags: normalized)

            return
          end
          return unless Legion::Apollo::Helpers::GaiaState.snapshot?(tags: tags, source_channel: source,
                                                                     access_scope: scope)

          tags.uniq.sort
        end

        def check_upsert_duplicate(content:, tags:, options:)
          hash = storage_hash(content: content, tags: tags, options: options)
          Legion::Apollo::Local::WRITE_MUTEX.synchronize do
            next unless db[:local_knowledge].where(tags: Legion::JSON.dump(tags)).empty?

            deduplicated_ingest(hash, expires_at: options[:expires_at])
          end
        end

        def persist_upsert(content:, tags:, options:, fields:, snapshot:)
          tag_json = Legion::JSON.dump(tags)
          Legion::Apollo::Local::WRITE_MUTEX.synchronize do
            existing = db[:local_knowledge].where(tags: tag_json).first
            return insert_upsert(content: content, tags: tags, fields: fields, options: options) unless existing
            return private_state_error if !snapshot && Legion::Apollo::Helpers::GaiaState.protected_row?(row: existing)

            update_upsert_entry(existing: existing, content: content, tags: tags, opts: options,
                                embedding_fields: fields)
          end
        end

        def insert_upsert(content:, tags:, fields:, options:)
          result = ingest_without_lock(content: content, tags: tags, embedding_fields: fields, **options)
          result[:mode] = :inserted if result[:mode] == :local
          result
        end

        def data_local_available?
          # The local store requires the optional legion-data adapter.
          defined?(Legion::Data::Local) && Legion::Data::Local.connected?
        end

        def db
          Legion::Data::Local.connection
        end

        def local_db_connection
          return unless started? && data_local_available?

          db
        end

        def local_db_usable?(connection)
          return false unless started? && connection

          connection.test_connection
        rescue Sequel::Error => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_local_db_usable)
          false
        end

        def content_hash(content)
          normalized = content.to_s.strip.downcase.gsub(/\s+/, ' ')
          Digest::MD5.hexdigest(normalized)
        end

        def start_without_lock
          return if @started

          # A standalone local store may start before the Apollo client boots.
          Legion::Settings.merge_settings(:apollo, Legion::Apollo::Settings.default)
          return unless Legion::Settings[:apollo][:local][:enabled] && data_local_available?
          return unless register_local_migrations

          log.info 'Legion::Apollo::Local started'
          @started = true
        end

        # Sequel is loaded by the optional local adapter. SQLite may wrap
        # an argument error from a migration in a database error.
        def register_local_migrations
          Legion::Data::Local.register_migrations(name: :apollo_local, path: Legion::Apollo::Local::MIGRATION_PATH)
          true
        rescue Sequel::Error => e
          case e.wrapped_exception
          when ArgumentError, NameError, TypeError, IndexError, FrozenError, NotImplementedError then raise
          end

          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :error, operation: 'apollo.local.register_migrations')
          false
        end

        def ingest_without_lock(content:, tags:, embedding_fields:, **opts) # rubocop:disable Metrics/MethodLength,Metrics/AbcSize
          content = normalize_text_input(content)
          raw_content = normalize_raw_content_input(opts[:raw_content], fallback: content)
          hash = storage_hash(content: content, tags: tags, options: opts)
          duplicate = deduplicated_ingest(hash, expires_at: opts[:expires_at])
          return duplicate if duplicate

          log.info do
            "Legion::Apollo::Local ingest accepted content_length=#{content.to_s.length} " \
              "tags=#{Array(tags).size} source_channel=#{opts[:source_channel]}"
          end
          log.debug { "Legion::Apollo::Local ingest tags=#{tags.size} source_channel=#{opts[:source_channel]}" }

          metadata = opts.dup
          metadata.delete(:raw_content)
          row = build_ingest_row(content: content, raw_content: raw_content, hash: hash, tags: tags, **metadata)
                .merge(embedding_fields)
          id = persist_ingest_row(row, metadata)
          mark_parent_superseded(metadata[:parent_knowledge_id]) if metadata[:parent_knowledge_id]

          log.info { "Legion::Apollo::Local ingest stored id=#{id}" }
          { success: true, mode: :local, id: id }
        rescue Sequel::UniqueConstraintViolation => e
          duplicate = deduplicated_ingest(hash, expires_at: opts[:expires_at])
          raise unless duplicate

          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_duplicate_ingest)
          duplicate
        end

        def build_ingest_row(content:, raw_content:, hash:, tags:, **opts) # rubocop:disable Metrics/MethodLength
          is_inference = opts[:is_inference] == true
          default_confidence = is_inference ? Legion::Apollo::Helpers::Confidence::INITIAL_INFERENCE_CONFIDENCE : 1.0
          ingest_metadata_columns(
            content:            content,
            raw_content:        raw_content,
            hash:               hash,
            tags:               tags,
            opts:               opts,
            is_inference:       is_inference,
            default_confidence: default_confidence
          ).merge(timestamp_columns)
        end

        def ingest_metadata_columns(context)
          ingest_base_columns(context)
            .merge(ingest_lineage_columns(context[:opts]))
            .merge(ingest_temporal_columns(context[:opts]))
        end

        def ingest_base_columns(context)
          opts = context[:opts]
          {
            content:      context[:content],
            raw_content:  context[:raw_content],
            content_hash: context[:hash],
            tags:         Legion::JSON.dump(context[:tags]),
            confidence:   opts[:confidence] || context[:default_confidence],
            is_inference: context[:is_inference]
          }.merge(ingest_source_columns(opts))
        end

        def ingest_source_columns(opts)
          { source_channel:          opts[:source_channel],
            source_agent:            opts[:source_agent],
            submitted_by:            opts[:submitted_by],
            access_scope:            opts[:access_scope] || 'global',
            identity_canonical_name: opts[:identity_canonical_name],
            identity_principal_id:   opts[:identity_principal_id],
            identity_id:             opts[:identity_id] }
        end

        def ingest_lineage_columns(opts)
          {
            forget_reason:       opts[:forget_reason],
            parent_knowledge_id: opts[:parent_knowledge_id],
            supersession_type:   opts[:supersession_type]
          }
        end

        def ingest_temporal_columns(opts)
          {
            valid_from: normalize_temporal_value(opts[:valid_from]),
            valid_to:   normalize_temporal_value(opts[:valid_to])
          }
        end

        def persist_ingest_row(row, opts = {})
          db.transaction do
            id = db[:local_knowledge].insert(row)
            sync_fts!(id, row[:content], row[:tags])
            create_source_link(id, opts) if opts[:source_uri]
            id
          end
        end

        def create_source_link(entry_id, opts)
          source = opts.slice(:source_uri, :source_hash, :extraction_method)
          db[:local_source_links].insert(
            source.merge(entry_id: entry_id, relevance_score: opts[:relevance_score] || 1.0,
                         created_at: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ'))
          )
        rescue Sequel::Error => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_create_source_link)
        end

        def deduplicated_ingest(hash, expires_at: nil) # rubocop:disable Metrics/MethodLength
          dataset = db[:local_knowledge].where(content_hash: hash)
          existing = dataset.select(:expires_at).first
          return unless existing

          now = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
          previous_expiry = existing[:expires_at]
          if previous_expiry && previous_expiry <= now
            dataset.where(Sequel.lit('expires_at <= ?', now))
                   .update(expires_at: expires_at || compute_expires_at, updated_at: now)
          end
          log.info 'Legion::Apollo::Local ingest deduplicated'
          { success: true, mode: :deduplicated }
        end

        def mark_parent_superseded(parent_id)
          return unless parent_id

          db[:local_knowledge].where(id: parent_id).update(is_latest: false)
          log.info { "Legion::Apollo::Local marked entry id=#{parent_id} as superseded" }
        rescue Sequel::Error => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_supersede_parent)
        end

        def generate_embedding(content:)
          return unless embedding_available?

          result = Legion::LLM.embed(normalize_text_input(content))
          vector = result.is_a?(Hash) ? result[:vector] : result
          vector if vector.is_a?(Array) && vector.any?
        rescue FrozenError
          raise
        rescue *embedding_errors => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: 'apollo.local.generate_embedding')
          nil
        end

        # The optional embedding provider may be installed after Apollo loads.
        def embedding_errors
          errors = [IOError, SystemCallError, RuntimeError, Legion::JSON::ParseError]
          errors << Legion::LLM::LLMError if defined?(Legion::LLM::LLMError)
          errors
        end

        def compute_expires_at
          years = Legion::Settings[:apollo][:local][:retention_years]
          (Time.now.utc + (years * 365.25 * 24 * 3600)).strftime('%Y-%m-%dT%H:%M:%S.%LZ')
        end

        def sync_fts!(id, content, tags_json)
          sql = 'INSERT INTO local_knowledge_fts(rowid, content, tags) ' \
                "VALUES (#{id}, #{db.literal(content)}, #{db.literal(tags_json)})"
          db.run(sql)
          log.debug { "Legion::Apollo::Local FTS synced id=#{id}" }
        end

        def embedding_columns(content:, options:, snapshot: false)
          embedding = generate_embedding(content: content) unless snapshot

          {
            embedding:   embedding ? Legion::JSON.dump(embedding) : nil,
            embedded_at: embedding ? Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ') : nil,
            expires_at:  options[:expires_at] || compute_expires_at
          }
        end

        def timestamp_columns
          now = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
          { created_at: now, updated_at: now }
        end

        def fts_search(text, as_of: nil) # rubocop:disable Metrics/MethodLength,Metrics/AbcSize
          now = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
          return yield active_knowledge_dataset(now: now, as_of: as_of) if text.to_s.strip.empty?

          tokens = text.to_s.scan(/[\p{L}\p{N}_]+/)
          return yield ilike_search(text, now: now, as_of: as_of) if tokens.empty?

          escaped = tokens.map { |t| %("#{t}") }.join(' ')
          temporal_sql, temporal_params = temporal_window_sql(as_of, table_alias: 'lk')
          yield db.fetch(
            'SELECT lk.* FROM local_knowledge lk ' \
            'INNER JOIN local_knowledge_fts fts ON lk.id = fts.rowid ' \
            "WHERE local_knowledge_fts MATCH ? AND lk.expires_at > ?#{temporal_sql} " \
            'ORDER BY fts.rank',
            escaped, now, *temporal_params
          )
        rescue Sequel::Error => e
          handle_exception(e, level: :warn, operation: 'apollo.local.fts_search', fallback: :ilike)
          yield ilike_search(text, now: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ'), as_of: as_of)
        end

        def ilike_search(text, now:, as_of: nil)
          safe_text = text.to_s.gsub('\\', '\\\\\\\\').gsub('%', '\%').gsub('_', '\_')
          active_knowledge_dataset(now: now, as_of: as_of)
            .where(Sequel.lit("content LIKE ? ESCAPE '\\' COLLATE NOCASE", "%#{safe_text}%"))
        end

        def filter_candidates(candidates, min_confidence:, tags:, options: {}) # rubocop:disable Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity,Metrics/MethodLength,Metrics/AbcSize
          include_inferences = options.fetch(:include_inferences, true)
          include_history = options.fetch(:include_history, false)
          as_of = options[:as_of]
          candidates = candidates.select { |c| (c[:confidence] || 0) >= min_confidence }
          candidates = candidates.reject { |row| Legion::Apollo::Helpers::GaiaState.protected_row?(row: row) }
          candidates = candidates.select { |c| temporally_valid?(c, as_of) }
          candidates = candidates.reject { |c| [1, true].include?(c[:is_inference]) } unless include_inferences
          unless include_history
            candidates = candidates.select { |c| c[:is_latest].nil? || c[:is_latest] == 1 || c[:is_latest] == true }
          end
          if tags && !tags.empty?
            tag_set = Array(tags).map(&:to_s)
            candidates = candidates.select do |c|
              entry_tags = parse_tags(c[:tags])
              tag_set.intersect?(entry_tags)
            end
          end
          pid = options[:requesting_principal_id]
          if pid
            candidates = candidates.select do |c|
              scope = c[:access_scope] || 'global'
              scope != 'private' || c[:identity_principal_id] == pid
            end
          end
          candidates
        end

        def active_knowledge_dataset(now:, as_of: nil)
          apply_temporal_window(db[:local_knowledge].where(Sequel.lit('expires_at > ?', now)), as_of)
        end

        def apply_temporal_window(dataset, as_of)
          return dataset if as_of.to_s.empty?

          dataset.where(
            Sequel.lit('(valid_from IS NULL OR valid_from <= ?) AND (valid_to IS NULL OR valid_to >= ?)', as_of, as_of)
          )
        end

        def temporal_window_sql(as_of, table_alias:)
          return ['', []] if as_of.to_s.empty?

          [
            " AND (#{table_alias}.valid_from IS NULL OR #{table_alias}.valid_from <= ?) " \
            "AND (#{table_alias}.valid_to IS NULL OR #{table_alias}.valid_to >= ?)",
            [as_of, as_of]
          ]
        end

        def temporally_valid?(row, as_of)
          return true if as_of.to_s.empty?

          valid_from = row[:valid_from]
          valid_to = row[:valid_to]
          (valid_from.nil? || valid_from <= as_of) && (valid_to.nil? || valid_to >= as_of)
        end

        def parse_tags(tags_json)
          return [] if tags_json.nil? || tags_json.empty?

          Legion::JSON.load(tags_json)
        rescue Legion::JSON::ParseError => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_parse_tags)
          []
        end

        # Some hosts load the LLM namespace without the embedding provider.
        def embedding_available?
          defined?(Legion::LLM) && Legion::LLM.respond_to?(:can_embed?) && Legion::LLM.can_embed?
        end

        def cosine_rerank(text:, candidates:)
          query_vec = generate_embedding(content: text)
          return candidates unless query_vec

          scored = candidates.map do |c|
            entry_vec = parse_embedding(c[:embedding])
            score = entry_vec ? Legion::Apollo::Helpers::Similarity.cosine_similarity(query_vec, entry_vec) : 0.0
            c.merge(similarity: score)
          end

          scored.sort_by { |c| -(c[:similarity] || 0) }
        end

        def parse_embedding(embedding_json)
          return nil if embedding_json.nil? || embedding_json.empty?

          parsed = Legion::JSON.load(embedding_json)
          parsed.is_a?(Array) ? parsed.map(&:to_f) : nil
        rescue Legion::JSON::ParseError => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_parse_embedding)
          nil
        end

        def normalize_text_input(value)
          if defined?(Legion::Apollo) && Legion::Apollo.respond_to?(:normalize_text_input, true)
            return Legion::Apollo.send(:normalize_text_input, value)
          end

          value.to_s
        rescue StandardError => e
          handle_exception(e, level: :debug, operation: 'apollo.local.normalize_text_input')
          value.to_s
        end

        def normalize_temporal_value(value)
          return nil if value.nil?

          text = value.respond_to?(:utc) ? value.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ') : value.to_s.strip
          return nil if text.empty?

          Time.parse(text).utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
        rescue StandardError
          nil
        end

        def normalize_raw_content_input(value, fallback:)
          if defined?(Legion::Apollo) && Legion::Apollo.respond_to?(:normalize_raw_content_input, true)
            return Legion::Apollo.send(:normalize_raw_content_input, value, fallback: fallback)
          end

          normalized = normalize_text_input(value)
          normalized.strip.empty? ? fallback : normalized
        end

        def normalize_tags_input(tags)
          limit = [Legion::Settings[:apollo][:max_tags].to_i, Legion::Apollo::Helpers::TagNormalizer::MAX_TAGS].min
          Legion::Apollo::Helpers::TagNormalizer.normalize(Array(tags)).first(limit)
        end

        def tag_query_result(tags:, results:)
          log.info { "Legion::Apollo::Local query_by_tags completed tag_count=#{tags.size} count=#{results.size}" }
          { success: true, results: results, count: results.size }
        end

        def query_by_tags_via_sql(connection:, tags:, limit:)
          now = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
          dataset = connection[:local_knowledge].where(Sequel.lit('expires_at > ?', now))
          visible_tag_rows(dataset: matching_tags(dataset: dataset, tags: tags), limit: limit)
        rescue Sequel::Error => e
          raise unless local_db_usable?(connection)

          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_query_by_tags_via_sql)
          query_by_tags_via_ruby(connection: connection, tags: tags, limit: limit)
        end

        def matching_tags(dataset:, tags:)
          tags.reduce(dataset) do |rows, tag|
            rows.where(Sequel.lit('EXISTS (SELECT 1 FROM json_each(local_knowledge.tags) WHERE json_each.value = ?)',
                                  tag))
          end
        end

        def visible_tag_rows(dataset:, limit:)
          visible = dataset.lazy.reject { |row| Legion::Apollo::Helpers::GaiaState.protected_row?(row: row) }
          limit.nil? ? visible.to_a : visible.first(limit)
        end

        def query_by_tags_via_ruby(connection:, tags:, limit:)
          raise Sequel::DatabaseConnectionError, 'local database unavailable' unless local_db_usable?(connection)

          candidates = connection[:local_knowledge]
                       .where(Sequel.lit('expires_at > ?', Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')))
                       .all

          results = candidates.select do |row|
            row_tags = parse_tags(row[:tags])
            tags.all? { |tag| row_tags.include?(tag) }
          end
          visible_tag_rows(dataset: results, limit: limit)
        end

        def storage_hash(content:, tags:, options:)
          return content_hash(content) unless Legion::Apollo::Helpers::GaiaState.reserved_tags?(tags: tags)

          # Deduplication must not acknowledge the same content in a different
          # agent partition, owner, domain or lifecycle record.
          Digest::SHA256.hexdigest(Legion::JSON.dump(['gaia', tags, options[:access_scope], content]))[0, 32]
        end

        def update_upsert_entry(existing:, content:, tags:, opts:, embedding_fields:) # rubocop:disable Metrics/MethodLength,Metrics/AbcSize
          content = normalize_text_input(content)
          tags_json = Legion::JSON.dump(tags)
          new_hash = storage_hash(content: content, tags: tags, options: opts)
          now = Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
          expires_at = embedding_fields[:expires_at]
          raw_content = opts.fetch(:raw_content) do
            existing[:raw_content] unless existing[:raw_content] == existing[:content]
          end

          db.transaction do
            db.run("DELETE FROM local_knowledge_fts WHERE rowid = #{existing[:id]}")
            db[:local_knowledge].where(id: existing[:id]).update(
              content:                 content,
              raw_content:             normalize_raw_content_input(raw_content, fallback: content),
              valid_from:              normalize_temporal_value(opts.fetch(:valid_from, existing[:valid_from])),
              valid_to:                normalize_temporal_value(opts.fetch(:valid_to, existing[:valid_to])),
              content_hash:            new_hash,
              tags:                    tags_json,
              embedding:               embedding_fields[:embedding],
              embedded_at:             embedding_fields[:embedded_at],
              confidence:              opts.fetch(:confidence, existing[:confidence]),
              expires_at:              expires_at,
              source_channel:          opts.fetch(:source_channel, existing[:source_channel]),
              source_agent:            opts.fetch(:source_agent, existing[:source_agent]),
              submitted_by:            opts.fetch(:submitted_by, existing[:submitted_by]),
              access_scope:            opts.fetch(:access_scope, existing[:access_scope]) || 'global',
              identity_canonical_name: opts.fetch(:identity_canonical_name, existing[:identity_canonical_name]),
              identity_principal_id:   opts.fetch(:identity_principal_id, existing[:identity_principal_id]),
              identity_id:             opts.fetch(:identity_id, existing[:identity_id]),
              updated_at:              now
            )
            sync_fts!(existing[:id], content, tags_json)
          end
          log.info { "Legion::Apollo::Local write_entry updated id=#{existing[:id]}" }
          { success: true, mode: :updated, id: existing[:id] }
        end

        def project_tier(entry, tier) # rubocop:disable Metrics/MethodLength
          case tier
          when :l0
            entry.slice(:id, :content_hash, :confidence, :tags, :source_channel, :is_inference, :is_latest).merge(
              summary: entry[:summary_l0] || entry[:content]&.slice(0, 200)
            )
          when :l1
            entry.slice(:id, :content_hash, :confidence, :tags, :source_channel, :is_inference, :is_latest).merge(
              summary: entry[:summary_l1] || entry[:content]&.slice(0, 1000)
            )
          else
            entry
          end
        end

        def inject_identity_context(opts)
          return opts unless defined?(Legion::Identity::Process)

          id = Legion::Identity::Process.identity_hash
          {
            identity_canonical_name: id[:canonical_name],
            identity_principal_id:   id[:db_principal_id],
            identity_id:             id[:db_identity_id]
          }.compact.merge(opts)
        rescue StandardError => e
          handle_exception(e, level: :warn, operation: 'apollo.local.inject_identity_context')
          opts
        end

        def not_started_error
          { success: false, error: :not_started }
        end
      end
    end
  end
end
