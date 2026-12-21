# frozen_string_literal: true

source 'https://rubygems.org'

gemspec

group :development, :test do
  data_path = File.expand_path('.ci-dependencies/legion-data', __dir__)
  if File.directory?(data_path)
    gem 'legion-data', '>= 1.11.12', path: data_path, require: false
  else
    gem 'legion-data', '>= 1.11.12', require: false
  end

  gem 'legion-transport', '>= 1.4.32', require: false
  gem 'rake'
  gem 'rspec', '~> 3.12'
  gem 'rubocop', '~> 1.64'
  gem 'rubocop-legion'
  gem 'rubocop-rspec', '~> 3.0'
  gem 'sequel'
  gem 'simplecov', require: false
  gem 'sqlite3'
end
