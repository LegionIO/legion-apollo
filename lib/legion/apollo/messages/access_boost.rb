# frozen_string_literal: true

require 'legion/logging'
require 'legion/apollo/messages/publication'

module Legion
  module Apollo
    module Messages
      # Envelope for publishing access-frequency boost events to the Apollo exchange.
      class AccessBoost
        include Legion::Logging::Helper
        include Legion::Apollo::Messages::Publication

        ROUTING_KEY = 'apollo.access.boost'
        EXCHANGE    = 'apollo'

        private

        def envelope(body:)
          Legion::Apollo::Messages::Envelope.new(
            exchange:    Legion::Apollo::Messages::AccessBoost::EXCHANGE,
            routing_key: Legion::Apollo::Messages::AccessBoost::ROUTING_KEY,
            type:        'apollo_access_boost',
            payload:     body,
            **body.slice(:reply_to, :correlation_id)
          )
        end
      end
    end
  end
end
