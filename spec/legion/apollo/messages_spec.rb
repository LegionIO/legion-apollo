# frozen_string_literal: true

require 'legion/apollo/messages/ingest'
require 'legion/apollo/messages/query'
require 'legion/apollo/messages/writeback'
require 'legion/apollo/messages/access_boost'
require 'legion/transport'

RSpec.describe 'Legion::Apollo::Messages' do
  let(:channel) do
    double('channel', using_publisher_confirmations?: false, confirm_select: true, wait_for_confirms: true)
  end
  let(:exchange) do
    instance_double(Legion::Transport::Exchange, name: 'legion.apollo', channel: channel, on_return: nil, publish: true)
  end

  before do
    Legion::Settings.register_library(:transport, Legion::Transport::Settings.default)
    allow(Legion::Transport::Exchange).to receive(:new).and_return(exchange)
  end

  shared_examples 'apollo message publisher' do |expected_exchange, expected_routing_key|
    it 'publishes using the Apollo exchange and routing key' do
      expect(described_class.new.publish(payload: '{"ok":true}')).to include(accepted: true)
      expect(Legion::Transport::Exchange).to have_received(:new).with(expected_exchange, tenant_id: 'default')
      expect(exchange).to have_received(:publish).with(
        '{"ok":true}',
        hash_including(routing_key: expected_routing_key, content_type: 'application/json', mandatory: true)
      )
      expect(channel).to have_received(:wait_for_confirms)
    end

    it 'rejects GAIA state before opening an exchange' do
      expect(Legion::Transport::Exchange).not_to receive(:new)
      payload = Legion::JSON.dump({ tags: %w[gaia response-attribution] })
      expect { described_class.new.publish(payload: payload) }.to raise_error(ArgumentError, 'private_gaia_state')
    end
  end

  describe Legion::Apollo::Messages::Ingest do
    it 'has correct routing key' do
      expect(Legion::Apollo::Messages::Ingest::ROUTING_KEY).to eq('legion.apollo.ingest')
    end

    it 'has correct exchange' do
      expect(Legion::Apollo::Messages::Ingest::EXCHANGE).to eq('legion.apollo')
    end

    it 'does not fail when transport is not available' do
      hide_const('Legion::Transport')
      expect { described_class.new.publish(payload: '{}') }.not_to raise_error
    end

    it 'separates knowledge content type and broker MIME type' do
      Legion::Settings[:transport][:connected] = true
      Legion::Apollo.start
      expect(Legion::Apollo.ingest(content: 'new item', content_type: :fact)).to include(success: true, mode: :async)
      expect(exchange).to have_received(:publish) do |encoded, envelope|
        expect(envelope).to include(routing_key: 'legion.apollo.ingest', content_type: 'application/json')
        expect(Legion::JSON.load(encoded)).to include(content: 'new item', content_type: 'fact')
      end
    end

    include_examples 'apollo message publisher',
                     Legion::Apollo::Messages::Ingest::EXCHANGE,
                     Legion::Apollo::Messages::Ingest::ROUTING_KEY
  end

  describe Legion::Apollo::Messages::Query do
    it 'has correct routing key' do
      expect(Legion::Apollo::Messages::Query::ROUTING_KEY).to eq('legion.apollo.query')
    end

    it 'sends the query responder a normalized query and the reply correlation' do
      Legion::Settings[:transport][:connected] = true
      Legion::Apollo.start
      result = Legion::Apollo.query(text: [{ text: 'lookup' }], reply_to: 'replies', correlation_id: 'request-id')
      expect(result).to eq(success: true, mode: :async)
      expect(exchange).to have_received(:publish) do |encoded, envelope|
        expect(envelope).to include(routing_key: 'legion.apollo.query', content_type: 'application/json',
                                    reply_to: 'replies', correlation_id: 'request-id')
        expect(Legion::JSON.load(encoded)).to include(action: 'query', query: 'lookup', limit: 5)
      end
    end

    it 'reports a rejected publication instead of claiming the request was accepted' do
      Legion::Settings[:transport][:connected] = true
      Legion::Apollo.start
      allow(channel).to receive(:wait_for_confirms).and_return(false)
      expect(Legion::Apollo.query(text: 'lookup')).to include(success: false)
    end

    include_examples 'apollo message publisher',
                     Legion::Apollo::Messages::Query::EXCHANGE,
                     Legion::Apollo::Messages::Query::ROUTING_KEY
  end

  describe Legion::Apollo::Messages::Writeback do
    it 'has correct routing key' do
      expect(Legion::Apollo::Messages::Writeback::ROUTING_KEY).to eq('legion.apollo.writeback.vectorize')
    end

    it 'sends a vectorized document directly to writeback storage' do
      described_class.new.publish(payload: { content: 'item', embedding: [0.1] })
      expect(exchange).to have_received(:publish).with(anything,
                                                       hash_including(routing_key: 'legion.apollo.writeback.store'))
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
