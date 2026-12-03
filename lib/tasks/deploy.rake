# frozen_string_literal: true

# Pre-cutover checks for a new production host. Run inside the production image
# with the production env, before pointing DNS at it:
#   docker run --rm --env-file prod.env last-artist-standing bin/rails deploy:preflight
# Exits non-zero if anything that would break the live site is wrong.
namespace :deploy do # rubocop:disable Metrics/BlockLength
  desc 'Check env, database, S3 and ImageMagick before a production cutover'
  task preflight: :environment do # rubocop:disable Metrics/BlockLength
    ActiveRecord::Base.logger = nil # keep the report readable
    failures = []
    check = lambda do |name, &blk|
      result = blk.call
      puts "  ok    #{name}#{": #{result}" if result.is_a?(String)}"
    rescue StandardError => e
      failures << name
      puts "  FAIL  #{name}: #{e.message}"
    end

    file_storage = ENV['CARRIERWAVE_STORAGE'] == 'file'
    required = %w[SECRET_KEY_BASE DATABASE_URL SENDGRID_USERNAME SENDGRID_PASSWORD SENDGRID_DOMAIN]
    required += %w[AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_S3_BUCKET] unless file_storage

    puts 'Environment'
    required.each do |var|
      check.call(var) { raise 'not set' if ENV[var].blank? }
    end
    check.call('SECRET_KEY_BASE length') do
      if ENV['SECRET_KEY_BASE'].to_s.length < 64
        raise 'shorter than 64 chars; is this really the old value?'
      end
    end

    puts 'Database'
    check.call('connection') { ActiveRecord::Base.connection.select_value('SHOW server_version') }
    check.call('no pending migrations') do
      if ActiveRecord::Base.connection_pool.migration_context.needs_migration?
        raise 'migrations pending'
      end
    end
    check.call('data present') do
      counts = { users: User.count, submissions: Submission.count, challenges: Challenge.count }
      raise "empty tables #{counts}" if counts[:users].zero?

      counts.map { |k, v| "#{k}=#{v}" }.join(' ')
    end

    puts 'Uploads'
    if file_storage
      check.call('file storage') { 'CARRIERWAVE_STORAGE=file (not S3)' }
    else
      check.call('existing image reachable on S3') do
        submission = Submission.where.not(drawing: [nil, '']).order(:id).last
        next 'no submissions yet' unless submission

        file = submission.drawing.file
        raise "missing #{file.path}" unless file.exists?

        file.path
      end
    end

    puts 'ImageMagick'
    check.call('hardened policy installed') do
      policy = `convert -list policy 2>&1`
      raise 'policy from docker/imagemagick-policy.xml not active' unless policy.include?('MVG')

      MiniMagick.cli_version.to_s
    end

    puts
    if failures.empty?
      puts 'Preflight passed.'
    else
      abort "Preflight FAILED: #{failures.join(', ')}"
    end
  end
end
