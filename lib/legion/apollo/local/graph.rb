# frozen_string_literal: true

require 'legion/json'
require 'legion/logging'
require 'legion/settings'
require 'time'

module Legion
  module Apollo
    module Local
      # Entity-relationship graph layer backed by local SQLite tables.
      # Entities are schema-flexible (type + name + domain + JSON attributes).
      # Relationships are directional typed edges between two entities.
      # Graph traversal expands one frontier batch per depth to avoid per-node queries.
      module Graph # rubocop:disable Metrics/ModuleLength
        VALID_RELATION_TYPES = %w[AFFECTS OWNED_BY DEPENDS_ON RELATED_TO SUPERSEDES].freeze
        class DatabaseUnavailable < StandardError; end

        class << self # rubocop:disable Metrics/ClassLength
          include Legion::Logging::Helper

          # --- Entity CRUD ---

          def create_entity(type:, name:, domain: nil, attributes: {}, **) # rubocop:disable Metrics/MethodLength
            connection = graph_connection
            now = timestamp
            id = Legion::Data::Model::Local::Apollo::Entity.on(database: connection).insert(
              entity_type: type.to_s,
              name:        name.to_s,
              domain:      domain&.to_s,
              attributes:  encode(attributes),
              created_at:  now,
              updated_at:  now
            )
            log.info { "Apollo::Local::Graph created entity id=#{id} type=#{type} name=#{name}" }
            { success: true, id: id }
          rescue Legion::Apollo::Local::Graph::DatabaseUnavailable, Sequel::Error => e
            handle_exception(
              e,
              level:       :error,
              operation:   'apollo.local.graph.create_entity',
              entity_type: type,
              name:        name
            )
            { success: false, error: e.message }
          end

          def find_entity(id:, **)
            connection = graph_connection
            row = Legion::Data::Model::Local::Apollo::Entity.on(database: connection).where(id: id).first
            return { success: false, error: :not_found } unless row

            log.debug { "Apollo::Local::Graph found entity id=#{id}" }
            { success: true, entity: decode_entity(row) }
          rescue Legion::Apollo::Local::Graph::DatabaseUnavailable, Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.local.graph.find_entity', entity_id: id)
            { success: false, error: e.message }
          end

          def find_entities_by_type(type:, limit: nil, **) # rubocop:disable Metrics/MethodLength
            connection = graph_connection
            limit ||= Legion::Settings[:apollo][:local][:graph][:entity_limit]
            return entity_results(rows: []) if limit.zero?

            rows = Legion::Data::Model::Local::Apollo::Entity.on(database: connection)
                                                             .where(entity_type: type.to_s).limit(limit).all
            entity_results(rows: rows)
          rescue Legion::Apollo::Local::Graph::DatabaseUnavailable, Sequel::Error => e
            handle_exception(
              e,
              level:       :error,
              operation:   'apollo.local.graph.find_entities_by_type',
              entity_type: type,
              limit:       limit
            )
            { success: false, error: e.message }
          end

          def find_entities_by_name(name:, limit: nil, **) # rubocop:disable Metrics/MethodLength
            connection = graph_connection
            limit ||= Legion::Settings[:apollo][:local][:graph][:entity_limit]
            return entity_results(rows: []) if limit.zero?

            rows = Legion::Data::Model::Local::Apollo::Entity.on(database: connection)
                                                             .where(name: name.to_s).limit(limit).all
            entity_results(rows: rows)
          rescue Legion::Apollo::Local::Graph::DatabaseUnavailable, Sequel::Error => e
            handle_exception(
              e,
              level:     :error,
              operation: 'apollo.local.graph.find_entities_by_name',
              name:      name,
              limit:     limit
            )
            { success: false, error: e.message }
          end

          def update_entity(id:, **fields) # rubocop:disable Metrics/MethodLength,Metrics/AbcSize
            connection = graph_connection
            now = timestamp
            updates = fields.slice(:entity_type, :name, :domain).transform_values(&:to_s)
            updates[:attributes] = encode(fields[:attributes]) if fields.key?(:attributes)
            updates[:updated_at] = now

            count = Legion::Data::Model::Local::Apollo::Entity.on(database: connection).where(id: id).update(updates)
            return { success: false, error: :not_found } if count.zero?

            log.info { "Apollo::Local::Graph updated entity id=#{id}" }
            { success: true, id: id }
          rescue Legion::Apollo::Local::Graph::DatabaseUnavailable, Sequel::Error => e
            handle_exception(
              e,
              level:     :error,
              operation: 'apollo.local.graph.update_entity',
              entity_id: id,
              fields:    fields.keys
            )
            { success: false, error: e.message }
          end

          def delete_entity(id:, **)
            result = delete_entity_transaction(id)
            return result unless result[:success]

            log.info { "Apollo::Local::Graph deleted entity id=#{id}" }
            result
          rescue Legion::Apollo::Local::Graph::DatabaseUnavailable, Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.local.graph.delete_entity', entity_id: id)
            { success: false, error: e.message }
          end

          # --- Relationship CRUD ---

          def create_relationship(source_id:, target_id:, relation_type:, attributes: {}, **) # rubocop:disable Metrics/MethodLength
            connection = graph_connection
            normalized_relation_type = normalize_relation_type(relation_type)
            return invalid_relation_type_error(relation_type) unless normalized_relation_type

            store_relationship(connection, source_id, target_id, normalized_relation_type, attributes)
          rescue Legion::Apollo::Local::Graph::DatabaseUnavailable => e
            handle_exception(e, level: :error, operation: 'apollo.local.graph.create_relationship',
                                source_id: source_id, target_id: target_id)
            { success: false, error: e.message }
          rescue Sequel::UniqueConstraintViolation => e
            duplicate = handle_duplicate_relationship(connection, source_id, target_id, normalized_relation_type)
            if duplicate
              handle_exception(e, level: :warn, operation: :apollo_duplicate_relationship)
              return duplicate
            end

            handle_exception(
              e,
              level:         :error,
              operation:     'apollo.local.graph.create_relationship',
              source_id:     source_id,
              target_id:     target_id,
              relation_type: normalized_relation_type
            )
            { success: false, error: e.message }
          rescue Sequel::Error => e
            handle_exception(
              e,
              level:         :error,
              operation:     'apollo.local.graph.create_relationship',
              source_id:     source_id,
              target_id:     target_id,
              relation_type: relation_type
            )
            { success: false, error: e.message }
          end

          def find_relationships(entity_id:, relation_type: nil, direction: :outbound, **) # rubocop:disable Metrics/MethodLength,Metrics/AbcSize
            connection = graph_connection
            edges = Legion::Data::Model::Local::Apollo::Relationship.on(database: connection)
            ds = case direction
                 when :inbound then edges.where(target_entity_id: entity_id)
                 when :both then edges.where(Sequel.or(source_entity_id: entity_id, target_entity_id: entity_id))
                 else edges.where(source_entity_id: entity_id)
                 end
            ds = ds.where(relation_type: relation_type.to_s.upcase) if relation_type
            rows = ds.all
            log.debug do
              "Apollo::Local::Graph found relationships entity_id=#{entity_id} direction=#{direction} " \
                "relation_type=#{relation_type || 'any'} count=#{rows.size}"
            end
            { success: true, relationships: rows.map { |r| decode_relationship(r) }, count: rows.size }
          rescue Legion::Apollo::Local::Graph::DatabaseUnavailable, Sequel::Error => e
            handle_exception(
              e,
              level:         :error,
              operation:     'apollo.local.graph.find_relationships',
              entity_id:     entity_id,
              relation_type: relation_type,
              direction:     direction
            )
            { success: false, error: e.message }
          end

          def delete_relationship(id:, **)
            connection = graph_connection
            count = Legion::Data::Model::Local::Apollo::Relationship.on(database: connection).where(id: id).delete
            return { success: false, error: :not_found } if count.zero?

            log.info { "Apollo::Local::Graph deleted relationship id=#{id}" }
            { success: true, id: id }
          rescue Legion::Apollo::Local::Graph::DatabaseUnavailable, Sequel::Error => e
            handle_exception(e, level: :error, operation: 'apollo.local.graph.delete_relationship', relationship_id: id)
            { success: false, error: e.message }
          end

          # --- Graph Traversal ---

          # Traverse from an entity following edges of the given relation_type.
          # Returns all reachable entities within max_depth hops by expanding one
          # frontier batch per depth level instead of querying neighbors per node.
          #
          # @param entity_id [Integer] starting entity id
          # @param relation_type [String, nil] filter by edge type (nil = any)
          # @param depth [Integer] maximum traversal depth (default 3, max 10)
          # @param direction [Symbol] :outbound (default) or :inbound
          # @return [Hash] { success:, nodes:, edges:, count: }
          def traverse(entity_id:, relation_type: nil, depth: nil, direction: :outbound, **) # rubocop:disable Metrics/MethodLength,Metrics/AbcSize
            connection = graph_connection
            depth ||= Legion::Settings[:apollo][:local][:graph][:default_depth]
            max_depth = depth.to_i.clamp(0, 10)
            rel_filter = relation_type&.to_s&.upcase

            visited_ids, edge_rows = run_traversal(connection, entity_id, rel_filter, max_depth, direction)
            entity_rows = Legion::Data::Model::Local::Apollo::Entity.on(database: connection).where(id: visited_ids).all

            {
              success: true,
              nodes:   entity_rows.map { |r| decode_entity(r) },
              edges:   edge_rows.map   { |r| decode_relationship(r) },
              count:   entity_rows.size
            }
          rescue Legion::Apollo::Local::Graph::DatabaseUnavailable, Sequel::Error => e
            handle_exception(
              e,
              level:         :error,
              operation:     'apollo.local.graph.traverse',
              entity_id:     entity_id,
              relation_type: relation_type,
              depth:         depth,
              direction:     direction
            )
            { success: false, error: e.message }
          end

          private

          def run_traversal(connection, start_id, rel_filter, max_depth, direction) # rubocop:disable Metrics/MethodLength
            visited   = Set.new([start_id])
            frontier  = [start_id]
            edge_rows = []

            max_depth.times do
              break if frontier.empty?

              rows = fetch_frontier_edges(connection, frontier, rel_filter, direction)
              edge_rows.concat(rows)
              frontier = next_frontier_ids(rows, direction).reject { |neighbor_id| visited.include?(neighbor_id) }.uniq
              frontier.each { |neighbor_id| visited.add(neighbor_id) }
            end

            [visited.to_a, edge_rows.uniq { |r| r[:id] }]
          end

          def fetch_frontier_edges(connection, frontier, rel_filter, direction)
            edges = Legion::Data::Model::Local::Apollo::Relationship.on(database: connection)
            ds = if direction == :inbound
                   edges.where(target_entity_id: frontier)
                 else
                   edges.where(source_entity_id: frontier)
                 end
            ds = ds.where(relation_type: rel_filter) if rel_filter
            ds.all
          end

          def next_frontier_ids(rows, direction)
            rows.map do |row|
              direction == :inbound ? row[:source_entity_id] : row[:target_entity_id]
            end
          end

          def normalize_relation_type(relation_type)
            normalized = relation_type.to_s.upcase
            return normalized if VALID_RELATION_TYPES.include?(normalized)

            nil
          end

          def invalid_relation_type_error(relation_type)
            log.warn { "Apollo::Local::Graph rejected invalid relation_type=#{relation_type}" }
            { success: false, error: :invalid_relation_type }
          end

          def store_relationship(connection, source_id, target_id, relation_type, attributes)
            existing = existing_relationship(connection, source_id, target_id, relation_type)
            return deduplicated_relationship(existing) if existing

            row = relationship_row(source_id, target_id, relation_type, attributes)
            id = Legion::Data::Model::Local::Apollo::Relationship.on(database: connection).insert(row)
            log.info { "Legion::Apollo::Local::Graph created relationship id=#{id} relation_type=#{relation_type}" }
            { success: true, id: id }
          end

          def existing_relationship(connection, source_id, target_id, relation_type)
            Legion::Data::Model::Local::Apollo::Relationship.on(database: connection).where(
              source_entity_id: source_id,
              target_entity_id: target_id,
              relation_type:    relation_type
            ).first
          end

          def deduplicated_relationship(existing)
            log.info do
              "Apollo::Local::Graph deduplicated relationship id=#{existing[:id]} " \
                "relation_type=#{existing[:relation_type]}"
            end
            { success: true, id: existing[:id], mode: :deduplicated }
          end

          def relationship_row(source_id, target_id, relation_type, attributes)
            now = timestamp
            {
              source_entity_id: source_id,
              target_entity_id: target_id,
              relation_type:    relation_type,
              attributes:       encode(attributes),
              created_at:       now,
              updated_at:       now
            }
          end

          def handle_duplicate_relationship(connection, source_id, target_id, relation_type)
            existing = existing_relationship(connection, source_id, target_id, relation_type)
            return deduplicated_relationship(existing) if existing

            nil
          end

          def delete_entity_transaction(id)
            connection = graph_connection
            connection.transaction do
              entities = Legion::Data::Model::Local::Apollo::Entity.on(database: connection)
              next({ success: false, error: :not_found }) unless entities.first(id: id)

              Legion::Data::Model::Local::Apollo::Relationship.on(database: connection)
                                                              .where(Sequel.or(source_entity_id: id,
                                                                               target_entity_id: id)).delete
              delete_entity_row(connection: connection, id: id)
              { success: true, id: id }
            end
          end

          def delete_entity_row(connection:, id:)
            Legion::Data::Model::Local::Apollo::Entity.on(database: connection).where(id: id).delete
          end

          def graph_connection
            unless defined?(Legion::Data::Local) && Legion::Data::Local.connected?
              raise Legion::Apollo::Local::Graph::DatabaseUnavailable, 'local database unavailable'
            end

            connection = Legion::Data::Local.connection
            raise Legion::Apollo::Local::Graph::DatabaseUnavailable, 'local database unavailable' unless connection

            require 'legion/apollo/local/models'
            connection
          end

          def timestamp
            Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ')
          end

          def encode(obj)
            return '{}' if obj.nil? || obj.empty?

            Legion::JSON.dump(obj)
          end

          def decode(json_str)
            return {} if json_str.nil? || json_str.strip.empty?

            Legion::JSON.load(json_str)
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: 'apollo.local.graph.decode')
            {}
          end

          def entity_results(rows:)
            log.debug { "Legion::Apollo::Local::Graph found entities count=#{rows.size}" }
            { success: true, entities: rows.map { |row| decode_entity(row) }, count: rows.size }
          end

          def decode_entity(row)
            {
              id:          row[:id],
              entity_type: row[:entity_type],
              name:        row[:name],
              domain:      row[:domain],
              attributes:  decode(row[:attributes]),
              created_at:  row[:created_at],
              updated_at:  row[:updated_at]
            }
          end

          def decode_relationship(row)
            {
              id:               row[:id],
              source_entity_id: row[:source_entity_id],
              target_entity_id: row[:target_entity_id],
              relation_type:    row[:relation_type],
              attributes:       decode(row[:attributes]),
              created_at:       row[:created_at],
              updated_at:       row[:updated_at]
            }
          end
        end
      end
    end
  end
end
