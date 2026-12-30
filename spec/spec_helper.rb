# frozen_string_literal: true

# Keep examples independent of the host DNS bootstrap cache.
ENV['LEGION_DNS_BOOTSTRAP'] = 'false'

require 'simplecov'
SimpleCov.start do
  add_filter '/spec/'
end

require 'legion/apollo'
require 'legion/data/local'

RSpec.configure do |config|
  config.before do
    Legion::Apollo.shutdown if Legion::Apollo.started?
    Legion::Settings.reset!
    Legion::Settings.load
    Legion::Settings.merge_settings(:apollo, Legion::Apollo::Settings.default)
  end
end
