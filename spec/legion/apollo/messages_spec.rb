# frozen_string_literal: true

require 'legion/apollo/messages/ingest'
require 'legion/apollo/messages/query'
require 'legion/apollo/messages/writeback'
require 'legion/apollo/messages/access_boost'

RSpec.describe 'Legion::Apollo::Messages' do
  shared_examples 'apollo message publisher' do |expected_exchange, expected_routing_key|
    let(:exchange) { instance_double('Legion::Transport::Exchange', publish: true) }

    before do
      stub_const('Legion::Transport', Module.new)
      stub_const('Legion::Transport::Exchange', Class.new)
      allow(Legion::Transport::Exchange).to receive(:new).and_return(exchange)
    end

    it 'publishes using the Apollo exchange and routing key' do
      described_class.new.publish(payload: '{"ok":true}')

      expect(Legion::Transport::Exchange).to have_received(:new).with(
        expected_exchange,
        type:        :topic,
        auto_delete: false
      )
      expect(exchange).to have_received(:publish).with(
        '{"ok":true}',
        routing_key: expected_routing_key
      )
    end

    it 'rejects GAIA state before opening an exchange' do
      expect(Legion::Transport::Exchange).not_to receive(:new)
      payload = Legion::JSON.dump({ tags: %w[gaia response-attribution] })
      expect { described_class.new.publish(payload: payload) }.to raise_error(ArgumentError, 'private_gaia_state')
    end
  end

  describe Legion::Apollo::Messages::Ingest do
    it 'has correct routing key' do
      expect(Legion::Apollo::Messages::Ingest::ROUTING_KEY).to eq('apollo.ingest')
    end

    it 'has correct exchange' do
      expect(Legion::Apollo::Messages::Ingest::EXCHANGE).to eq('apollo')
    end

    it 'does not fail when transport is not available' do
      expect { described_class.new.publish(payload: '{}') }.not_to raise_error
    end

    include_examples 'apollo message publisher',
                     Legion::Apollo::Messages::Ingest::EXCHANGE,
                     Legion::Apollo::Messages::Ingest::ROUTING_KEY
  end

  describe Legion::Apollo::Messages::Query do
    it 'has correct routing key' do
      expect(Legion::Apollo::Messages::Query::ROUTING_KEY).to eq('apollo.query')
    end

    include_examples 'apollo message publisher',
                     Legion::Apollo::Messages::Query::EXCHANGE,
                     Legion::Apollo::Messages::Query::ROUTING_KEY
  end

  describe Legion::Apollo::Messages::Writeback do
    it 'has correct routing key' do
      expect(Legion::Apollo::Messages::Writeback::ROUTING_KEY).to eq('apollo.writeback')
    end

    include_examples 'apollo message publisher',
                     Legion::Apollo::Messages::Writeback::EXCHANGE,
                     Legion::Apollo::Messages::Writeback::ROUTING_KEY
  end

  describe Legion::Apollo::Messages::AccessBoost do
    it 'has correct routing key' do
      expect(Legion::Apollo::Messages::AccessBoost::ROUTING_KEY).to eq('apollo.access.boost')
    end

    include_examples 'apollo message publisher',
                     Legion::Apollo::Messages::AccessBoost::EXCHANGE,
                     Legion::Apollo::Messages::AccessBoost::ROUTING_KEY
  end
end
