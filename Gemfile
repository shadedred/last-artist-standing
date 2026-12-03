# frozen_string_literal: true

source 'https://rubygems.org'

ruby '4.0.10'

gem 'rails', '~> 8.1.4'

# Asset pipeline: Sprockets kept (directive-based manifests, server-rendered
# .js.slim responses). Bootstrap 5.3.8 (Sass source + dist JS) and Popper
# 2.11.8 are vendored in vendor/assets; jquery-rails supplies jQuery 3.7 and
# rails-ujs comes from actionview.
gem 'autoprefixer-rails'
gem 'dartsass-sprockets'
gem 'jquery-rails'
gem 'sprockets-rails'
gem 'terser'

gem 'bcrypt', '~> 3.1'
gem 'jbuilder'
gem 'slim-rails'
gem 'will_paginate', '~> 4.0'
gem 'redcarpet', '~> 3.6'
gem 'strftime', '~> 1.0.0'

# Image uploads
gem 'carrierwave', '~> 3.1'
gem 'fog-aws', '~> 3.33'
gem 'mini_magick', '~> 5.4'

gem 'pg', '~> 1.6'
gem 'puma', '>= 7.0'

# Cross-site authentication
gem 'jwt', '~> 3.1'
gem 'rack-cors', '~> 3.0'

gem 'figaro'

# Error logging
gem 'sentry-rails'
gem 'sentry-ruby'

# Gems that left Ruby's default set and are needed by dependencies.
gem 'ostruct'

gem 'tzinfo-data', platforms: %i[windows jruby]

group :development, :test do
  gem 'debug', require: 'debug/prelude'
  gem 'dotenv-rails'
  gem 'rspec-rails', '~> 8.0'
  gem 'rubocop', require: false
  gem 'rubocop-rails', require: false
  gem 'rubocop-rspec', require: false
end

group :test do
  gem 'database_cleaner-active_record', '~> 2.2'
  gem 'factory_bot', '~> 6.5'
  gem 'rails-controller-testing'
  gem 'simplecov', require: false
end

group :development do
  gem 'web-console'
end

group :production do
  # Configures Rails for Cloudflare so that request.remote_ip works correctly.
  gem 'cloudflare-rails'
end
