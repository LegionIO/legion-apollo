# frozen_string_literal: true

require 'legion/logging'

module Legion
  module Apollo
    module Helpers
      # Confidence constants and predicate helpers for Apollo knowledge entries.
      # DB-dependent methods live in lex-apollo; only pure-function logic here.
      module Confidence
        include Legion::Logging::Helper

        module_function

        INITIAL_CONFIDENCE     = 0.5
        CORROBORATION_BOOST    = 0.15
        CONTRADICTION_PENALTY  = 0.20
        DECAY_RATE             = 0.005
        WRITE_GATE_THRESHOLD   = 0.3
        HIGH_CONFIDENCE        = 0.8
        ARCHIVE_THRESHOLD      = 0.1
        INITIAL_INFERENCE_CONFIDENCE = 0.35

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
          confidence.to_f >= WRITE_GATE_THRESHOLD
        end

        def high_confidence?(confidence:, **)
          confidence.to_f >= HIGH_CONFIDENCE
        end
      end
    end
  end
end
