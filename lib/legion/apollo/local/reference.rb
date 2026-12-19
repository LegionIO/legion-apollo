# frozen_string_literal: true

require 'digest/sha2'
require 'legion/json'
require 'legion/logging/helper'

module Legion
  module Apollo
    # Approval of a document is independent of the node's knowledge database.
    module Local
      class << self
        include Legion::Logging::Helper
      end

      # A trusted local operator approves one document revision for one
      # relationship and project. Possession alone never supplies the scope.
      class Reference
        include Legion::Logging::Helper

        MAX_BYTES = 262_144
        DIGEST = /\A[0-9a-f]{64}\z/

        class << self
          include Legion::Logging::Helper
        end

        attr_reader :id

        def self.approve(scope:, content:, sha256:, approved:, **)
          return unless approved.equal?(true) && digest?(value: scope) && digest?(value: sha256)

          text = approved_text(content: content)
          return unless text
          return unless Digest::SHA256.hexdigest(text) == sha256

          new(scope: scope, content: text, sha256: sha256)
        end

        def self.approved_text(content:, **)
          return unless content.instance_of?(String)
          return unless content.bytesize.between?(1, Legion::Apollo::Local::Reference::MAX_BYTES)

          text = content.dup.force_encoding(Encoding::UTF_8).freeze
          text if text.valid_encoding? && text.match?(/\S/) && !text.match?(/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/)
        end

        def self.digest?(value:, **)
          value.instance_of?(String) && value.ascii_only? && Legion::Apollo::Local::Reference::DIGEST.match?(value)
        end
        private_class_method :new, :digest?, :approved_text

        def initialize(scope:, content:, sha256:, **)
          @scope = scope.dup.freeze
          @content = content
          @id = Digest::SHA256.hexdigest("local-reference-v1:#{@scope}:#{sha256}").freeze
          freeze
        end

        def read(scope:, **)
          @content if frozen? && scope.instance_of?(String) && @scope == scope
        end

        # Ruby's inspection, JSON, Psych and Marshal hooks have fixed calling conventions.
        def inspect(**)
          '#<Legion::Apollo::Local::Reference private>'
        end

        alias to_s inspect

        def to_json(*, **)
          Legion::JSON.dump({ gaia_private: true })
        end

        def encode_with(_coder, **)
          raise TypeError, 'local references cannot be serialized'
        end

        def marshal_dump(**)
          raise TypeError, 'local references cannot be serialized'
        end

        private

        def initialize_copy(_source)
          raise TypeError, 'local references cannot be copied'
        end
      end

      def self.approve_reference(scope:, content:, sha256:, approved:, **)
        Legion::Apollo::Local::Reference.approve(scope: scope, content: content, sha256: sha256, approved: approved)
      end
    end
  end
end
