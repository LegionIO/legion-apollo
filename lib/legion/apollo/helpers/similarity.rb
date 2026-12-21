# frozen_string_literal: true

require 'legion/logging'
require 'legion/settings'

module Legion
  module Apollo
    module Helpers
      # Pure cosine similarity math and match classification for Apollo vectors.
      module Similarity
        include Legion::Logging::Helper

        module_function

        def cosine_similarity(vec_a:, vec_b:, **) # rubocop:disable Metrics/MethodLength,Metrics/AbcSize
          return 0.0 if vec_a.nil? || vec_b.nil? || vec_a.empty? || vec_b.empty?
          return 0.0 unless vec_a.size == vec_b.size

          dot = 0.0
          mag_a = 0.0
          mag_b = 0.0

          vec_a.size.times do |i|
            a = vec_a[i].to_f
            b = vec_b[i].to_f
            dot   += a * b
            mag_a += a * a
            mag_b += b * b
          end

          denom = Math.sqrt(mag_a) * Math.sqrt(mag_b)
          denom.zero? ? 0.0 : (dot / denom)
        end

        def classify_match(similarity:, **)
          thresholds = Legion::Settings[:apollo][:similarity]
          case similarity
          when thresholds[:exact]..1.0 then :exact
          when thresholds[:high]...thresholds[:exact] then :high
          when thresholds[:corroboration]...thresholds[:high] then :corroboration
          when thresholds[:related]...thresholds[:corroboration] then :related
          else :unrelated
          end
        end
      end
    end
  end
end
