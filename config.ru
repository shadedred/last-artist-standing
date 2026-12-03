# frozen_string_literal: true

require_relative 'config/environment'

# RAILS_RELATIVE_URL_ROOT lets the app be served under a sub-path (e.g. a
# staging copy at https://example.org/dadtest/). Unset => served at /.
relative_root = ENV.fetch('RAILS_RELATIVE_URL_ROOT', '').chomp('/')
if relative_root.empty?
  run Rails.application
else
  map(relative_root) { run Rails.application }
end
