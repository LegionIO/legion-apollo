# frozen_string_literal: true

require 'legion/apollo/helpers/tag_normalizer'

RSpec.describe Legion::Apollo::Helpers::TagNormalizer do
  describe '.normalize' do
    it 'downcases and deduplicates' do
      expect(described_class.normalize(tags: %w[Foo foo BAR])).to eq(%w[foo bar])
    end

    it 'strips invalid characters' do
      expect(described_class.normalize(tags: ['hello world!'])).to eq(%w[hello_world_])
    end

    it 'allows a lower deployment limit while preserving the tag ceiling' do
      tags = (1..30).map { |i| "tag#{i}" }
      expect(described_class.normalize(tags: tags).size).to eq(20)
      Legion::Settings[:apollo][:max_tags] = 0
      expect(described_class.normalize(tags: tags)).to be_empty
      Legion::Settings[:apollo][:max_tags] = 100
      expect(described_class.normalize(tags: tags).size).to eq(20)
    end

    it 'handles nil and empty' do
      expect(described_class.normalize(tags: nil)).to eq([])
      expect(described_class.normalize(tags: [])).to eq([])
    end
  end
end
