# frozen_string_literal: true

require 'legion/logging'
require 'legion/apollo/helpers/gaia_state'

module Legion
  module Apollo
    module Messages
      # Envelope for publishing knowledge ingest requests to the Apollo exchange.
      class Ingest
        include Legion::Logging::Helper

        ROUTING_KEY = 'apollo.ingest'
        EXCHANGE    = 'apollo'

        def publish(payload:, **)
          Legion::Apollo::Helpers::GaiaState.check_publication!(payload: payload)
          # The client also runs offline without the optional legion-transport gem.
          unless defined?(Legion::Transport)
            log.warn 'Legion::Apollo::Messages::Ingest skipped because Legion::Transport is unavailable'
            return
          end

          exchange_name = Legion::Apollo::Messages::Ingest::EXCHANGE
          exchange = Legion::Transport::Exchange.new(exchange_name, type: :topic, auto_delete: false)
          routing_key = Legion::Apollo::Messages::Ingest::ROUTING_KEY
          exchange.publish(payload, routing_key: routing_key)
          log.info { "Legion::Apollo::Messages::Ingest routing_key=#{routing_key} bytes=#{payload.to_s.bytesize}" }
        end
      end
    end
  end
end
