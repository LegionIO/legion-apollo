# frozen_string_literal: true

require 'legion/logging'
require 'legion/settings'

module Legion
  module Apollo
    module Helpers
      # Apollo entry vocabulary and configured confidence thresholds.
      module Confidence
        include Legion::Logging::Helper

        module_function

        STATUSES = %i[pending confirmed disputed deprecated archived].freeze

        CONTENT_TYPES = %i[
          fact observation hypothesis procedure opinion
          question answer summary analysis synthesis
        ].freeze

        def valid_status?(status:, **)
          STATUSES.include?(status&.to_sym)
        end

        def valid_content_type?(type:, **)
          CONTENT_TYPES.include?(type&.to_sym)
        end

        def above_write_gate?(confidence:, **)
          confidence.to_f >= Legion::Settings[:apollo][:confidence][:write_gate]
        end

        def high_confidence?(confidence:, **)
          confidence.to_f >= Legion::Settings[:apollo][:confidence][:high]
        end
      end
    end
  end
end
