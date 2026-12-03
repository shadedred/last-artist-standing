# frozen_string_literal: true

require 'carrierwave/orm/activerecord'
require 'carrierwave/storage/file'
require 'carrierwave/storage/fog'

CarrierWave.configure do |config|
  # The file-based backend *must* be used in testing,
  # and the S3-based backend *must* be used in production.
  # In the development environment, S3 will be used if possible,
  # but if it's not configured, fall back to the file-based backend.
  # CARRIERWAVE_STORAGE=file forces local storage (e.g. a staging container
  # with a mounted volume and no S3 bucket).
  s3_configured = ENV['AWS_S3_BUCKET'].present?
  config.storage = if Rails.env.test? || ENV['CARRIERWAVE_STORAGE'] == 'file' ||
                      (Rails.env.development? && !s3_configured)
                     :file
                   else
                     :fog
                   end
  # Local-file URLs must include the sub-path when served under one.
  config.base_path = ENV['RAILS_RELATIVE_URL_ROOT'].to_s.chomp('/')
  config.enable_processing = false if Rails.env.test?
end
