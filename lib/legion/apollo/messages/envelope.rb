# frozen_string_literal: true

require 'legion/logging/helper'
require 'legion/apollo/helpers/gaia_state'
require 'legion/transport/message'

module Legion
  module Apollo
    module Messages
      # Loaded only for an active transport. Keep the business payload separate
      # from the broker envelope, especially the two meanings of content_type.
      class Envelope < Legion::Transport::Message
        include Legion::Logging::Helper

        def exchange(**)
          Legion::Transport::Exchange
        end

        def message(**)
          Legion::Apollo::Helpers::GaiaState.check_publication!(payload: @options.fetch(:payload))
        end

        def deliver!(**)
          publish!(mandatory: true, publisher_confirm: true, spool: false)
        rescue Legion::Transport::PublishRejected, Legion::Transport::PayloadTooLarge,
               Legion::Transport::EncryptionNotReady => e
          raise IOError, "Apollo publication rejected (#{e.class.name})"
        end
      end
    end
  end
end
