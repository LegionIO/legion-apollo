# frozen_string_literal: true

require 'legion/logging'
require 'legion/apollo/messages/publication'

module Legion
  module Apollo
    module Messages
      # Envelope for publishing knowledge writeback events to the Apollo exchange.
      class Writeback
        include Legion::Logging::Helper
        include Legion::Apollo::Messages::Publication

        ROUTING_KEY = 'legion.apollo.writeback.vectorize'
        STORE_ROUTING_KEY = 'legion.apollo.writeback.store'
        EXCHANGE = 'legion.apollo'

        private

        def envelope(body:)
          Legion::Apollo::Messages::Envelope.new(
            exchange:    Legion::Apollo::Messages::Writeback::EXCHANGE,
            routing_key: routing_key(body: body),
            type:        'apollo_writeback',
            payload:     body,
            **body.slice(:reply_to, :correlation_id)
          )
        end

        def routing_key(body:)
          if body[:has_embedding] == true || (body[:embedding].is_a?(Array) && body[:embedding].any?)
            Legion::Apollo::Messages::Writeback::STORE_ROUTING_KEY
          else
            Legion::Apollo::Messages::Writeback::ROUTING_KEY
          end
        end
      end
    end
  end
end
