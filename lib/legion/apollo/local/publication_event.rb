# frozen_string_literal: true

require 'legion/apollo/local/publication_target'

module Legion
  module Apollo
    module Local
      # Validated technical content and its immutable event receipt.
      class PublicationEvent
        include Legion::Logging::Helper
        include Legion::Apollo::Helpers::Input
        include Legion::Apollo::Local::PublicationValidation

        attr_reader :content, :options, :receipt, :record, :target, :digest

        def initialize(content:, options:, publication:, **)
          raise ArgumentError, 'invalid publication receipt' unless receipt?(publication)
          raise ArgumentError, 'publication content must be text' unless content.is_a?(String)

          @content = content.dup.freeze
          @options = snapshot_values(options)
          reference = snapshot_values(publication[:task_reference])
          @receipt = snapshot_values(publication).merge(task_reference: reference).freeze
          prepare
        end

        def attributes(**)
          task = @receipt[:task_reference]
          { target_sha256: @target.sha256, event_id: @receipt[:event_id], content_digest: @digest,
            task_scope_sha256: task[:scope_sha256], task_id: task[:task_id], attempt_id: task[:attempt_id],
            predecessor_event_id: @receipt[:predecessor_event_id] }
        end

        private

        def prepare
          validate_options!
          validate_content!
          runner, function = @record[:situation].split('#', 2)
          @target = Legion::Apollo::Local::PublicationTarget.new(
            source_agent: @options[:source_agent], source_channel: @options[:source_channel], runner_class: runner,
            function: function, scope_sha256: @receipt[:task_reference][:scope_sha256], event_id: @receipt[:event_id]
          )
          @digest = Digest::SHA256.hexdigest(@content)
        end

        def validate_options!
          unless @options[:scope] == :local && @options[:access_scope] == 'private'
            raise ArgumentError, 'publication requires local private storage'
          end
          raise ArgumentError, 'publication must be a task outcome' unless @options[:source_channel] == 'task_outcome'
          raise ArgumentError, 'publication cannot be inferred' unless @options.fetch(:is_inference, false) == false
          raise ArgumentError, 'publication cannot have an owner or parent' if owned_publication?
        end

        def owned_publication?
          @options.values_at(:identity_principal_id, :identity_id, :identity_canonical_name, :parent_knowledge_id)
                  .any? { |value| !value.nil? }
        end

        def validate_content!
          raise ArgumentError, 'publication content must be exact UTF-8' unless exact_content?

          @record = Legion::JSON.load(@content)
          raise ArgumentError, 'invalid publication content' unless matching_record?
          raise ArgumentError, 'protected publication' if protected_content?
        rescue Legion::JSON::ParseError => e
          raise ArgumentError, "invalid publication JSON: #{e.class}"
        end

        def exact_content?
          @content.encoding == Encoding::UTF_8 && normalize_text_input(@content) == @content
        end

        def protected_content?
          Legion::Apollo::Helpers::GaiaState.restricted?(payload: @options.merge(content: @content))
        end

        def snapshot_values(values)
          values.transform_values { |value| value.is_a?(String) ? value.dup.freeze : value }.freeze
        end

        def matching_record?
          return false unless @record.is_a?(Hash) && @record[:situation].is_a?(String)
          return false if @record.key?(:recorded_at) || @record.key?(:confidence)
          return false unless @record[:evidence] == 'technical_execution' && %w[success
                                                                                failure].include?(@record[:outcome])

          expected = { event_id: @receipt[:event_id], task_reference: @receipt[:task_reference],
      source_agent: @options[:source_agent] }
          @record.slice(*expected.keys) == expected
        end
      end
    end
  end
end
