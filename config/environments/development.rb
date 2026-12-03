# frozen_string_literal: true

Rails.application.configure do
  # Formerly config/secrets.yml.
  config.secret_key_base =
    '446679dfd37d231ad48e0b0a5bf8ee74b8eb3ca9818fe2b0059bde32d4e39dcd2c2f3cc9a05798e121b4face44afabc1f5e608bd099e6cac477b96f55d985b77'

  config.enable_reloading = true
  config.eager_load = false
  config.consider_all_requests_local = true
  config.action_controller.perform_caching = false

  if ENV['REDIRECT_MAIL'] == 'unix'
    config.action_mailer.default_url_options =
      if ENV['DEVELOPMENT_TLS'].present?
        { protocol: 'https', host: "#{ENV['DEVELOPMENT_TLS']}:3001" }
      else
        { host: 'localhost:3000' }
      end
    config.action_mailer.delivery_method = :sendmail
  else
    config.action_mailer.raise_delivery_errors = true
    config.action_mailer.default_url_options = { host: ENV.fetch('MAILER_HOST', 'localhost:3000') }
  end

  config.active_support.deprecation = :log
  config.active_record.migration_error = :page_load

  config.assets.debug = true
  config.assets.digest = true
  config.assets.raise_runtime_errors = true

  # Allow the web console from Docker's bridge network.
  config.web_console.allowed_ips = %w[172.16.0.0/12 192.168.0.0/16]
  config.hosts << ENV['DEVELOPMENT_TLS'] if ENV['DEVELOPMENT_TLS'].present?
end
