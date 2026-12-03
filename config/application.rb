# frozen_string_literal: true

require_relative 'boot'

require 'rails'
# Only the frameworks this app uses (no Active Storage/Cable/Text/Mailbox).
require 'active_model/railtie'
require 'active_job/railtie'
require 'active_record/railtie'
require 'action_controller/railtie'
require 'action_mailer/railtie'
require 'action_view/railtie'
require 'sprockets/railtie'

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module Workspace
  class Application < Rails::Application
    # NOTE: `config.load_defaults` is intentionally NOT called. The app has
    # always run on the framework's base defaults (e.g. optional belongs_to,
    # which account-deletion feedback relies on). Newer defaults should be
    # adopted one at a time, each verified against spec/integration.

    # Time.zone stays UTC (the nightly rollover is defined in UTC).

    # --- Session/cookie compatibility with the pre-upgrade (Rails 6.1) app ---
    # These pin the formats that existing user cookies were written in, so the
    # upgrade deploy does not log everyone out. See
    # spec/integration/session_continuity_spec.rb before changing any of them.
    config.action_dispatch.cookies_serializer = :json

    # Refuse redirects to other hosts unless a redirect opts in with
    # `allow_other_host: true`. `redirect_back` then falls back to its
    # fallback_location instead of following a foreign Referer.
    config.action_controller.action_on_open_redirect = :raise
    config.active_support.key_generator_hash_digest_class = OpenSSL::Digest::SHA1
    config.action_dispatch.use_authenticated_cookie_encryption = false
    config.action_dispatch.use_cookies_with_metadata = false
  end
end
