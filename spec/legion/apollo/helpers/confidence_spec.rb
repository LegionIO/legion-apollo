# frozen_string_literal: true

require 'legion/apollo/helpers/confidence'

RSpec.describe Legion::Apollo::Helpers::Confidence do
  it 'validates statuses' do
    expect(described_class.valid_status?(status: :confirmed)).to be true
    expect(described_class.valid_status?(status: :invalid)).to be false
  end

  it 'validates content types' do
    expect(described_class.valid_content_type?(type: :fact)).to be true
    expect(described_class.valid_content_type?(type: :invalid)).to be false
  end

  it 'checks write gate' do
    expect(described_class.above_write_gate?(confidence: 0.5)).to be true
    expect(described_class.above_write_gate?(confidence: 0.2)).to be false
  end

  it 'checks high confidence' do
    expect(described_class.high_confidence?(confidence: 0.9)).to be true
    expect(described_class.high_confidence?(confidence: 0.5)).to be false
  end

  it 'uses the current thresholds without replacing a zero write gate' do
    Legion::Settings.with_overlay(apollo: { confidence: { write_gate: 0, high: 0.95 } }) do
      expect(described_class.above_write_gate?(confidence: 0)).to be(true)
      expect(described_class.high_confidence?(confidence: 0.9)).to be(false)
    end
    expect(described_class.above_write_gate?(confidence: 0)).to be(false)
    expect(described_class.high_confidence?(confidence: 0.9)).to be(true)
  end
end
