# frozen_string_literal: true

require 'legion/logging/helper'

module Legion
  module Apollo
    module Helpers
      # The standalone local store and full client accept the same text blocks.
      module Input
        include Legion::Logging::Helper

        private

        def normalize_text_input(value)
          text = value.is_a?(Array) ? join_text_blocks(value) : extract_text_fragment(value)
          sanitize_text_input(text)
        end

        def join_text_blocks(blocks)
          fragments = blocks.map { |entry| extract_text_fragment(entry).strip }
          joined = fragments.reject(&:empty?).join("\n")
          joined.empty? ? blocks.to_s : joined
        end

        def sanitize_text_input(value)
          text = value.to_s.dup
          text = text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: '')
          text = text.scrub('') unless text.valid_encoding?
          text.delete("\u0000")
        end

        def normalize_raw_content_input(value, fallback:)
          normalized = normalize_text_input(value)
          normalized.strip.empty? ? fallback : normalized
        end

        def extract_text_fragment(value)
          case value
          when Array
            value.map { |entry| extract_text_fragment(entry) }.join("\n")
          when Hash
            extract_hash_text(value)
          else
            value.to_s
          end
        end

        def extract_hash_text(value)
          text = value[:text] || value['text']
          return text if text.is_a?(String)

          %i[content query prompt message input value summary].each do |key|
            candidate = value[key] || value[key.to_s]
            return extract_text_fragment(candidate) unless candidate.nil?
          end

          value.values.map { |entry| extract_text_fragment(entry) }.join("\n")
        end

        def inject_identity_context(opts)
          return opts unless defined?(Legion::Identity::Process)

          id = Legion::Identity::Process.identity_hash
          {
            identity_canonical_name: id[:canonical_name],
            identity_principal_id:   id[:db_principal_id],
            identity_id:             id[:db_identity_id]
          }.compact.merge(opts)
        end
      end
    end
  end
end
