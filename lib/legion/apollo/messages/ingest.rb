# frozen_string_literal: true

require 'legion/logging'
require 'legion/apollo/messages/publication'

module Legion
  module Apollo
    module Messages
      # Envelope for publishing knowledge ingest requests to the Apollo exchange.
      class Ingest
        include Legion::Logging::Helper
        include Legion::Apollo::Messages::Publication

        ROUTING_KEY = 'legion.apollo.ingest'
        EXCHANGE    = 'legion.apollo'

        private

        def envelope(body:)
          Legion::Apollo::Messages::Envelope.new(
            exchange:    Legion::Apollo::Messages::Ingest::EXCHANGE,
            routing_key: Legion::Apollo::Messages::Ingest::ROUTING_KEY,
            type:        'apollo_ingest',
            payload:     body,
            **body.slice(:reply_to, :correlation_id)
          )
        end
      end
    end
  end
end
