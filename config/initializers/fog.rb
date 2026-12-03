# frozen_string_literal: true

# S3 storage for uploads. Skipped when CARRIERWAVE_STORAGE=file (staging copies
# without AWS credentials), since fog validates credentials at boot.
unless ENV['CARRIERWAVE_STORAGE'] == 'file'
  CarrierWave.configure do |config|
    config.fog_credentials = {
      provider: 'AWS',
      aws_access_key_id: ENV.fetch('AWS_ACCESS_KEY_ID', nil),
      aws_secret_access_key: ENV.fetch('AWS_SECRET_ACCESS_KEY', nil),
      region: ENV['AWS_REGION'] || 'us-east-2'
    }
    config.fog_directory = ENV.fetch('AWS_S3_BUCKET', nil)
    config.fog_public = true
  end
end
