# frozen_string_literal: true

require 'legion/logging/helper'
require 'legion/apollo/helpers/gaia_state'

module Legion
  module Apollo
    module Messages
      # Validate before touching the optional transport, including on offline nodes.
      module Publication
        include Legion::Logging::Helper

        def publish(payload:, **)
          body = Legion::Apollo::Helpers::GaiaState.check_publication!(payload: payload)
          unless defined?(Legion::Transport)
            log.warn 'Apollo message skipped because Legion::Transport is unavailable'
            return
          end

          require 'legion/apollo/messages/envelope'
          envelope(body: body).deliver!
        end
      end
    end
  end
end
