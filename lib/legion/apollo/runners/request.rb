# frozen_string_literal: true

require 'legion/logging'
require 'legion/settings'

module Legion
  module Apollo
    module Runners
      # GAIA retrieves from both available stores by default.
      module Request
        class << self
          include Legion::Logging::Helper

          def retrieve(text:, limit: nil, scope: nil, **)
            scope ||= Legion::Settings[:apollo][:local][:default_query_scope]
            log.info { "Legion::Apollo::Runners::Request retrieve delegated text_length=#{text.to_s.length}" }
            Legion::Apollo.retrieve(text: text, limit: limit, scope: scope.to_sym, **)
          end
        end
      end
    end
  end
end
