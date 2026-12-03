# frozen_string_literal: true

Rails.application.configure do
  # Fixed so sessions minted by the pre-upgrade app (spec/fixtures/legacy_cookies)
  # can be verified. Formerly config/secrets.yml.
  config.secret_key_base =
    '1bb7872c37eec25dcf360f45a088065eeaf504da9a0d42c06de9fa22640e568be0d9cf3ec966fe3be90bb388be47ca26097822447f4512cc5958781d0a8fda36'

  config.enable_reloading = false
  config.eager_load = ENV['CI'].present?

  config.public_file_server.enabled = true
  config.public_file_server.headers = { 'Cache-Control' => 'public, max-age=3600' }

  config.consider_all_requests_local = true
  config.action_controller.perform_caching = false
  config.cache_store = :null_store

  # Raise exceptions instead of rendering exception templates.
  config.action_dispatch.show_exceptions = :none

  config.action_controller.allow_forgery_protection = false

  config.action_mailer.delivery_method = :test
  config.action_mailer.default_url_options = { host: 'localhost:3000' }

  config.active_support.deprecation = :stderr
  config.active_support.test_order = :random
end
