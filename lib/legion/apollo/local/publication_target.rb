# frozen_string_literal: true

require 'legion/apollo/local/publication_validation'

module Legion
  module Apollo
    module Local
      # Canonical identity of an explicit publication target.
      class PublicationTarget
        include Legion::Logging::Helper
        include Legion::Apollo::Local::PublicationValidation

        attr_reader :attributes, :event_id, :sha256

        def initialize(source_agent:, source_channel:, **operation)
          @attributes = operation.merge(source_agent: source_agent, source_channel: source_channel)
          @event_id = operation[:event_id]
          validate!
          parts = [source_agent, source_channel, operation[:runner_class].delete_prefix('::'),
                   operation[:function].to_s, operation[:scope_sha256]]
          @sha256 = Digest::SHA256.hexdigest(Legion::JSON.dump(parts))
        end

        private

        def validate!
          unless source?(@attributes[:source_agent]) && source?(@attributes[:source_channel])
            raise ArgumentError,
                  'invalid history source'
          end
          raise ArgumentError, 'invalid publication operation' unless operation?(@attributes[:runner_class],
                                                                                 @attributes[:function])
          raise ArgumentError, 'invalid publication scope' unless digest?(@attributes[:scope_sha256])
          raise ArgumentError, 'invalid publication event' unless digest?(@event_id)
        end
      end
    end
  end
end
