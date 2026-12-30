# frozen_string_literal: true

source 'https://rubygems.org'

gemspec

group :development, :test do
  gem 'legion-data', '>= 1.11.12', require: false

  gem 'legion-transport', '>= 1.4.32', require: false
  gem 'rake'
  gem 'rspec', '~> 3.12'
  gem 'rubocop', '~> 1.64'
  gem 'rubocop-legion'
  gem 'rubocop-rspec', '~> 3.0'
  gem 'sequel'
  gem 'simplecov', require: false
  gem 'sqlite3', force_ruby_platform: RUBY_VERSION.start_with?('4.1.') && RUBY_PATCHLEVEL.negative?
end
