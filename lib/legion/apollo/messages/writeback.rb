# frozen_string_literal: true

require 'legion/logging'
require 'legion/apollo/helpers/gaia_state'

module Legion
  module Apollo
    module Messages
      # Envelope for publishing knowledge writeback events to the Apollo exchange.
      class Writeback
        include Legion::Logging::Helper

        ROUTING_KEY = 'apollo.writeback'
        EXCHANGE    = 'apollo'

        def publish(payload:, **)
          Legion::Apollo::Helpers::GaiaState.check_publication!(payload: payload)
          # The client also runs offline without the optional legion-transport gem.
          unless defined?(Legion::Transport)
            log.warn 'Legion::Apollo::Messages::Writeback skipped because Legion::Transport is unavailable'
            return
          end

          exchange_name = Legion::Apollo::Messages::Writeback::EXCHANGE
          exchange = Legion::Transport::Exchange.new(exchange_name, type: :topic, auto_delete: false)
          routing_key = Legion::Apollo::Messages::Writeback::ROUTING_KEY
          exchange.publish(payload, routing_key: routing_key)
          log.info { "Legion::Apollo::Messages::Writeback routing_key=#{routing_key} bytes=#{payload.to_s.bytesize}" }
        end
      end
    end
  end
end
