# frozen_string_literal: true

module Legion
  module Apollo
    module Local
      # Optional embedding generation and local similarity ranking.
      module Embeddings
        include Legion::Logging::Helper

        private

        def generate_embedding(content:)
          return unless embedding_available?

          text = normalize_text_input(content)
          log.info "action=gaia_llm_call source=legion-apollo operation=local api=embed input_bytes=#{text.bytesize}"
          embedding_vector(result: Legion::LLM.embed(text))
        rescue FrozenError
          raise
        rescue *embedding_errors => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: 'apollo.local.generate_embedding')
          nil
        end

        def embedding_vector(result:, **)
          vector = result.is_a?(Hash) ? result[:vector] : result
          vector if vector.is_a?(Array) && vector.any?
        end

        def embedding_errors
          errors = [IOError, SystemCallError, RuntimeError, Legion::JSON::ParseError]
          errors << Legion::LLM::LLMError if defined?(Legion::LLM::LLMError)
          errors
        end

        def embedding_columns(content:, options:, snapshot: false)
          embedding = generate_embedding(content: content) unless snapshot

          {
            embedding:   embedding ? Legion::JSON.dump(embedding) : nil,
            embedded_at: embedding ? Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%LZ') : nil,
            expires_at:  options[:expires_at] || compute_expires_at
          }
        end

        def embedding_available?
          defined?(Legion::LLM) && Legion::LLM.respond_to?(:can_embed?) && Legion::LLM.can_embed?
        end

        def cosine_rerank(text:, candidates:)
          query_vec = generate_embedding(content: text)
          return candidates unless query_vec

          scored = candidates.map do |c|
            entry_vec = parse_embedding(c[:embedding])
            score = Legion::Apollo::Helpers::Similarity.cosine_similarity(vec_a: query_vec, vec_b: entry_vec)
            c.merge(similarity: score)
          end

          scored.sort_by { |c| -c[:similarity] }
        end

        def parse_embedding(embedding_json)
          return nil if embedding_json.nil? || embedding_json.empty?

          parsed = Legion::JSON.load(embedding_json)
          parsed.is_a?(Array) ? parsed.map(&:to_f) : nil
        rescue Legion::JSON::ParseError => e
          failure = Legion::Apollo::Helpers::GaiaState::PrivateError.new(error_class: e.class.name)
          handle_exception(failure, level: :warn, operation: :apollo_parse_embedding)
          nil
        end
      end
    end
  end
end
