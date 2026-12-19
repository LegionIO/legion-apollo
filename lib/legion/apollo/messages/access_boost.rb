# frozen_string_literal: true

require 'legion/logging'
require 'legion/apollo/helpers/gaia_state'

module Legion
  module Apollo
    module Messages
      # Envelope for publishing access-frequency boost events to the Apollo exchange.
      class AccessBoost
        include Legion::Logging::Helper

        ROUTING_KEY = 'apollo.access.boost'
        EXCHANGE    = 'apollo'

        def publish(payload:, **)
          Legion::Apollo::Helpers::GaiaState.check_publication!(payload: payload)
          # The client also runs offline without the optional legion-transport gem.
          unless defined?(Legion::Transport)
            log.warn 'Legion::Apollo::Messages::AccessBoost skipped because Legion::Transport is unavailable'
            return
          end

          exchange_name = Legion::Apollo::Messages::AccessBoost::EXCHANGE
          exchange = Legion::Transport::Exchange.new(exchange_name, type: :topic, auto_delete: false)
          routing_key = Legion::Apollo::Messages::AccessBoost::ROUTING_KEY
          exchange.publish(payload, routing_key: routing_key)
          log.info { "Legion::Apollo::Messages::AccessBoost routing_key=#{routing_key} bytes=#{payload.to_s.bytesize}" }
        end
      end
    end
  end
end
