# frozen_string_literal: true

module Legion
  module Apollo
    module Local
      # Technical identifier syntax shared by opt-in publication operations.
      module PublicationValidation
        include Legion::Logging::Helper

        DIGEST = /\A[0-9a-f]{64}\z/
        SOURCE = /\A[A-Za-z0-9][A-Za-z0-9_:.-]{0,127}\z/
        RUNNER = /\A(?:::)?[A-Za-z_]\w*(?:::[A-Za-z_]\w*)*\z/
        FUNCTION = /\A[A-Za-z_]\w{0,127}[?!]?\z/
        ATTEMPT = /\A[A-Za-z0-9_.:-]{0,128}\z/

        private

        def digest?(value)
          value.is_a?(String) && DIGEST.match?(value)
        end

        def source?(value)
          value.is_a?(String) && SOURCE.match?(value)
        end

        def operation?(runner, function)
          runner.is_a?(String) && runner.bytesize <= 256 && RUNNER.match?(runner) &&
            (function.is_a?(String) || function.is_a?(Symbol)) && FUNCTION.match?(function.to_s)
        end

        def task_reference?(reference)
          case reference
          in { task_id: Integer => id, attempt_id: String => attempt, scope_sha256: String => scope, **nil }
            id.positive? && ATTEMPT.match?(attempt) && DIGEST.match?(scope)
          else
            false
          end
        end

        def receipt?(receipt)
          case receipt
          in { event_id: String => event, task_reference: reference, predecessor_event_id: previous, **nil }
            digest?(event) && task_reference?(reference) && (previous.nil? || digest?(previous))
          else
            false
          end
        end
      end
    end
  end
end
