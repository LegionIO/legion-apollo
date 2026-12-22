# frozen_string_literal: true

require 'digest/sha2'
require 'legion/apollo/settings'
require 'legion/json'
require 'legion/logging/helper'
require 'legion/settings'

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
          return unless approved_size?(bytes: content.bytesize)

          text = content.dup.force_encoding(Encoding::UTF_8).freeze
          text if text.valid_encoding? && text.match?(/\S/) && !text.match?(/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/)
        end

        def self.approved_size?(bytes:, **)
          return false unless bytes.between?(1, Legion::Apollo::Settings::MAX_REFERENCE_BYTES)

          # A standalone approval can precede Apollo and settings startup. Reading
          # settings before a loader exists would start configuration and DNS discovery.
          return true unless Legion::Settings.loader

          # Before startup the host can supply only the reference override.
          # Do not mutate its partially loaded settings to approve a document.
          apollo = Legion::Settings[:apollo]
          return true unless apollo && apollo[:local]&.key?(:reference_max_bytes)

          limit = apollo[:local][:reference_max_bytes]
          limit.is_a?(Integer) && bytes <= limit
        end

        def self.digest?(value:, **)
          value.instance_of?(String) && value.ascii_only? && Legion::Apollo::Local::Reference::DIGEST.match?(value)
        end
        private_class_method :new, :digest?, :approved_text, :approved_size?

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
