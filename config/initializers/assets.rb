# frozen_string_literal: true

# Be sure to restart your server when you modify this file.

# Version of your assets, change this if you want to expire all your assets.
Rails.application.config.assets.version = '1.0'

# Add additional assets to the asset load path
# Rails.application.config.assets.paths << Emoji.images_path

# Precompile additional assets.
# application.js, application.css, and all non-JS/CSS in app/assets folder are already added.
# (The old paper-kit theme entries were removed along with its unreferenced
# vendored files; popper.js is also bundled into application.js.)
Rails.application.config.assets.precompile += %w[popper.js]

# Vendored Bootstrap 5.3 Sass still uses features Dart Sass deprecates (@import,
# global built-in functions, if(), red()/green()/blue()-style color functions).
# It compiles correctly; silence the noise until Bootstrap 6 moves to modules.
Rails.application.config.sass.silence_deprecations = %w[import global-builtin color-functions if-function]
