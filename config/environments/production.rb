# frozen_string_literal: true

Rails.application.configure do
  # secret_key_base comes from ENV['SECRET_KEY_BASE']. It MUST be the same
  # value the pre-upgrade app used, or every existing session is invalidated.

  config.enable_reloading = false
  config.eager_load = true
  config.consider_all_requests_local = false
  config.action_controller.perform_caching = true

  # The app serves its own static files and assets (previously done by the
  # rails_12factor gem) so it can run as a single container behind a load balancer.
  config.public_file_server.enabled = true
  config.public_file_server.headers = { 'Cache-Control' => "public, max-age=#{1.year.to_i}" }

  config.assets.js_compressor = :terser
  config.assets.compile = false
  config.assets.digest = true

  config.force_ssl = true
  # Load balancer health checks arrive over plain HTTP.
  config.ssl_options = { redirect: { exclude: ->(request) { request.path == '/up' } } }

  # Log to STDOUT (previously done by rails_12factor).
  config.logger = ActiveSupport::TaggedLogging.logger($stdout)
  config.log_tags = [:request_id]
  config.log_level = ENV.fetch('RAILS_LOG_LEVEL', 'debug')
  config.silence_healthcheck_path = '/up'

  config.i18n.fallbacks = true
  config.active_support.report_deprecations = false
  config.active_record.dump_schema_after_migration = false

  config.action_mailer.raise_delivery_errors = true
  # MAIL_DELIVERY_METHOD=file writes mail to tmp/mails instead of SendGrid
  # (staging copies without mail credentials).
  config.action_mailer.delivery_method = ENV.fetch('MAIL_DELIVERY_METHOD', 'smtp').to_sym
  host = ENV.fetch('SENDGRID_DOMAIN', nil)
  config.action_mailer.default_url_options = { host: host }
  config.action_mailer.smtp_settings = {
    address: 'smtp.sendgrid.net',
    port: '587',
    authentication: :plain,
    user_name: ENV.fetch('SENDGRID_USERNAME', nil),
    password: ENV.fetch('SENDGRID_PASSWORD', nil),
    domain: ENV.fetch('SENDGRID_DOMAIN', nil),
    enable_starttls_auto: true
  }
end
