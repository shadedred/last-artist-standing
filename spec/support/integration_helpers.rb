# frozen_string_literal: true

require 'rake'

# Shared helpers for the full-stack request specs in spec/integration.
#
# These specs exist to pin the *observable* behaviour of the app (HTTP status,
# redirects, rendered content, DB side effects, mail, cookies) so the framework
# upgrade can be verified. They must only use public request-spec APIs so that
# they run unchanged on Rails 6.1 and Rails 8.
module IntegrationHelpers
  # A date inside the "Summer Challenge 2022" season from db/data/challenges.yaml.
  FROZEN_NOW = Time.utc(2022, 7, 15, 12, 0, 0)
  PASSWORD = 'password'
  APP_ENV_VARS = %w[
    MODERATOR_APPLICATIONS_DEADLINE DAD_DOMAIN DISABLE_REGISTRATION BLOCK_HEROKU
    X_AUTH_HOST X_AUTH_SECRET REDIRECT_MAIL AWS_S3_BUCKET SENTRY_DSN
  ].freeze

  def self.load_tasks_once
    return if @tasks_loaded

    Rails.application.load_tasks
    @tasks_loaded = true
  end

  def run_task(name, *args)
    IntegrationHelpers.load_tasks_once
    task = Rake::Task[name]
    task.reenable
    task.invoke(*args)
  end

  # Seeds the database the same way production was seeded: the real YAML
  # loader tasks for challenges/badges/badge maps and patch notes, plus the
  # SiteStatus singleton. Challenge id 1 must be "Do Art Daily".
  SEEDED_TABLES = %w[challenges badges badge_maps patch_notes patch_entries site_statuses].freeze

  def seed_site!(rollover: FROZEN_NOW.to_date)
    # IDs matter (challenge 1 is DAD, badge 1 is excluded from profiles, patch
    # entries are matched to notes by id), so start every seeded table from 1.
    SEEDED_TABLES.each do |t|
      ActiveRecord::Base.connection.execute("TRUNCATE #{t} RESTART IDENTITY CASCADE")
    end
    run_task('dad_tasks:update_database')
    run_task('dad_tasks:update_patch_notes')
    SiteStatus.create!(current_rollover: rollover)
    raise 'Challenge 1 must be DAD' unless Challenge.find(1).name == 'Do Art Daily'
  end

  def dad_challenge
    Challenge.find(1)
  end

  def current_season
    Challenge.find_by!(name: 'Summer Challenge 2022')
  end

  # Logs in through the real login endpoint (remote form => xhr JS request).
  # Renders errors the way production does (public/404.html etc.) instead of
  # raising, so a spec can assert the status a real visitor gets.
  def as_production_errors
    config = Rails.application.env_config
    previous = config['action_dispatch.show_exceptions']
    config['action_dispatch.show_exceptions'] = :all
    yield
  ensure
    config['action_dispatch.show_exceptions'] = previous
  end

  def log_in_as(user, password: PASSWORD)
    post '/login', params: { session: { email: user.email, password: password } }, xhr: true
    expect(response).to have_http_status(:ok)
    user
  end

  def log_out
    delete '/logout'
  end

  def logged_in_user_id
    session[:user_id]
  end

  def admin_user(**attrs)
    create(:user, is_admin: true, **attrs)
  end

  def moderator_user(**attrs)
    create(:user, is_moderator: true, **attrs)
  end

  def png_upload(name = 'lastan_1.png')
    Rack::Test::UploadedFile.new(Rails.root.join('app/assets/images', name), 'image/png')
  end

  def fixture_upload(name, mime)
    Rack::Test::UploadedFile.new(Rails.root.join('spec/fixtures/files', name), mime)
  end

  # Temporarily sets ENV vars for the duration of the block.
  def with_env(vars)
    old = vars.keys.to_h { |k| [k, ENV.fetch(k.to_s, nil)] }
    vars.each { |k, v| ENV[k.to_s] = v }
    yield
  ensure
    old.each { |k, v| ENV[k.to_s] = v }
  end

  def mail_deliveries
    ActionMailer::Base.deliveries
  end

  # Body text with tags stripped and whitespace collapsed, for content assertions.
  def page_text
    Nokogiri::HTML(response.body).text.squish
  end
end

RSpec.configure do |config|
  config.include IntegrationHelpers, type: :request
  config.include ActiveSupport::Testing::TimeHelpers, type: :request

  # Everything under spec/integration is a full-stack request spec, frozen at
  # IntegrationHelpers::FROZEN_NOW with production seed data loaded.
  config.define_derived_metadata(file_path: %r{/spec/integration/}) do |metadata|
    metadata[:type] = :request
    metadata[:integration] = true
  end

  # Seed once per run, committed, before the per-example DatabaseCleaner
  # transactions start; each example's changes to seed data are rolled back.
  config.before(:suite) do
    if RSpec.world.filtered_examples.values.flatten.any? { |e| e.metadata[:integration] }
      Object.new.extend(IntegrationHelpers).seed_site!
    end
  end

  config.around(:each, :integration) do |example|
    ActionMailer::Base.deliveries.clear
    # Older unit specs mutate ENV without restoring it; start each integration
    # example from a clean slate for every env var the app reads.
    clean = IntegrationHelpers::APP_ENV_VARS.to_h { |k| [k, nil] }
    example.example_group_instance.with_env(clean) do
      travel_to(IntegrationHelpers::FROZEN_NOW) { example.run }
    end
  end
end
