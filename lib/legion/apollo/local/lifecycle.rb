# frozen_string_literal: true

module Legion
  module Apollo
    module Local
      # Lifecycle of the selected local Apollo store.
      module Lifecycle
        include Legion::Logging::Helper

        def start(**)
          Legion::Apollo::Local::LIFECYCLE_MUTEX.synchronize do
            start_without_lock
          rescue FrozenError
            raise
          rescue IOError, SystemCallError, RuntimeError, Legion::JSON::ParseError => e
            failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
            handle_exception(failure, level: :error, operation: 'apollo.local.start')
            @connection = nil
          end
        end

        def shutdown(**)
          Legion::Apollo::Local::LIFECYCLE_MUTEX.synchronize do
            @connection = nil
            log.info 'Legion::Apollo::Local shutdown'
          rescue FrozenError
            raise
          rescue IOError, SystemCallError, RuntimeError => e
            failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
            handle_exception(failure, level: :warn, operation: 'apollo.local.shutdown')
          end
        end

        def started?(**)
          !@connection.nil? && data_local_available? && @connection.equal?(Legion::Data::Local.connection)
        end

        def reset!(**)
          Legion::Apollo::Local::LIFECYCLE_MUTEX.synchronize do
            @connection = nil
          end
        end

        private

        def data_local_available?
          # The local store requires the optional legion-data adapter.
          !defined?(Legion::Data::Local).nil? && Legion::Data::Local.connected?
        end

        def local_db_connection
          return unless started? && data_local_available?

          Legion::Data::Local.connection
        end

        def local_db_usable?
          return false unless started?

          @connection.test_connection
        rescue Sequel::Error => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_local_db_usable)
          false
        end

        def start_without_lock
          return if started?

          @connection = nil
          # A standalone local store may start before the Apollo client boots.
          Legion::Settings.register_library(:apollo, Legion::Apollo::Settings.default)
          return unless Legion::Settings[:apollo][:enabled] && Legion::Settings[:apollo][:local][:enabled]
          return unless data_local_available?
          return unless register_local_migrations

          @connection = Legion::Data::Local.connection
          log.info 'Legion::Apollo::Local started'
          true
        end

        def register_local_migrations
          Legion::Data::Local.register_migrations(name: :apollo_local, path: Legion::Apollo::Local::MIGRATION_PATH)
          require 'legion/apollo/local/models'
          true
        rescue Sequel::Error => e
          case e.wrapped_exception
          when ArgumentError, NameError, TypeError, IndexError, FrozenError, NotImplementedError then raise
          end

          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :error, operation: 'apollo.local.register_migrations')
          false
        end

        def not_started_error
          { success: false, error: :not_started }
        end
      end
    end
  end
end
