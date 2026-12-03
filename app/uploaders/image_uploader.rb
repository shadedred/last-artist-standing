# frozen_string_literal: true

class ImageUploader < CarrierWave::Uploader::Base
  include CarrierWave::MiniMagick

  # Reject anything whose bytes aren't actually an image, whatever its name says
  # (the content-type allowlist alone falls back to the file extension).
  before :cache, :verify_image_signature!

  process resize_to_limit: [3000, 3000], if: :requires_resize?
  process :strip_exif

  # Only real images may be uploaded: the extension must be one of these AND the
  # file's detected type (from its content, not its name) must be an image type.
  # APNGs are supported as PNGs; .jfif/.jpe/.pjpeg/.pjp are JPEG aliases that
  # Windows and some browsers save with. WebP and AVIF are modern formats every
  # current browser can display. The content check below is what really decides.
  def extension_allowlist
    %w[apng png jpg jpeg jfif jpe pjpeg pjp gif webp avif]
  end

  def content_type_allowlist
    %w[image/png image/apng image/jpeg image/gif image/webp image/avif]
  end

  def size_range
    1..10.megabytes
  end

  # Override the directory where uploaded files will be stored.
  def store_dir
    # FIXME: This sort of instanceof dispatch isn't good OO practice.
    case model
    when Submission
      "submissions/#{path_safe(model.user.name)}/#{mounted_as}/#{model.id}"
    when Badge
      "badges/#{model.id}/#{mounted_as}"
    when User
      "users/#{path_safe(model.name)}/#{mounted_as}"
    end
    # FIXME: There should probably be error handling for an undefined case.
  end

  # Alternative versions of uploaded files.

  version :thumb do
    process :remove_animation, if: :animated_gif?
    process resize_to_fill: [150, 150]
  end

  version :avatar, from_version: :thumb do
    process resize_to_fill: [50, 50]
  end

  protected

  IMAGE_SIGNATURES = %w[image/png image/jpeg image/gif image/webp image/avif].freeze

  def verify_image_signature!(new_file)
    path = new_file&.path
    detected = path && File.open(path, 'rb') { |io| Marcel::MimeType.for(io) }
    return if IMAGE_SIGNATURES.include?(detected)

    raise CarrierWave::IntegrityError, I18n.t('errors.messages.content_type_allowlist_error',
                                              content_type: detected || 'unknown',
                                              allowed_types: IMAGE_SIGNATURES.join(', '))
  end

  def remove_animation
    manipulate!(&:collapse!)
  end

  def strip_exif
    # FIXME: Other file types like PNG can also contain unwanted metadata,
    #   which should probably also be stripped.
    # FIXME: Is the content type really not filtered at all to allow these redundant media types?
    #   And if not, is there a better way to determine file type?
    # PNG/GIF keep their existing behaviour (stripping would also drop colour profiles).
    return unless %w[image/jpeg image/jpg image/webp image/avif].include?(content_type)

    manipulate! do |img|
      img.strip
      img = yield(img) if block_given?
      img
    end
  end

  def animated_gif?(file)
    animated = false
    # FIXME: This check should probably also apply to APNGs.
    if %w[image/gif image/webp].include?(content_type) && file
      examining_image = ::MiniMagick::Image.open(file.file)
      animated = true if examining_image.layers.count > 1
    end
    model.is_animated_gif = animated if model.is_a? Submission
    animated
  end

  def requires_resize?(file)
    # FIXME: Under what circumstances would 'file' be falsy?
    #   And is returning false the correct behavior in that circumstance?
    #   (This also applies to other predicates.)
    if file
      width, height = ::MiniMagick::Image.open(file.file)[:dimensions]
      # TODO: What is the purpose of this check or resizing?
      #   It does not prevent extreme dimensions (e.g. 1x9000000),
      #   and neither does it prevent large files (size_range does that).
      return width * height > 9_000_000
    end
    false
  end

  # Usernames are used as a directory name. Neutralise `.`/`..` segments so a
  # name like "../../x" can't escape the upload directory. Every other name maps
  # to exactly the same path as before, so existing files keep resolving.
  def path_safe(name)
    name.to_s.split('/', -1).map do |segment|
      %w[. ..].include?(segment) ? segment.tr('.', '_') : segment
    end.join('/')
  end
end
