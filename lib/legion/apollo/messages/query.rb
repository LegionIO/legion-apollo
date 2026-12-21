# frozen_string_literal: true

require 'legion/logging'
require 'legion/apollo/messages/publication'

module Legion
  module Apollo
    module Messages
      # Envelope for publishing knowledge query requests to the Apollo exchange.
      class Query
        include Legion::Logging::Helper
        include Legion::Apollo::Messages::Publication

        ROUTING_KEY = 'legion.apollo.query'
        EXCHANGE    = 'legion.apollo'

        private

        def envelope(body:)
          Legion::Apollo::Messages::Envelope.new(
            exchange:    Legion::Apollo::Messages::Query::EXCHANGE,
            routing_key: Legion::Apollo::Messages::Query::ROUTING_KEY,
            type:        'apollo_query',
            payload:     body,
            **body.slice(:reply_to, :correlation_id)
          )
        end
      end
    end
  end
end
