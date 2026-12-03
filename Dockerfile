# syntax=docker/dockerfile:1
# Production image. Build: docker build -t last-artist-standing .
# Run:  docker run -e DATABASE_URL=... -e SECRET_KEY_BASE=... -p 3000:3000 last-artist-standing

ARG RUBY_VERSION=4.0.10
FROM ruby:${RUBY_VERSION}-slim-bookworm AS base
WORKDIR /rails
# nodejs: ExecJS runtime required at boot by terser/autoprefixer-rails.
RUN apt-get update -qq && apt-get install -y --no-install-recommends \
      curl imagemagick libpq5 libyaml-0-2 nodejs postgresql-client \
    && rm -rf /var/lib/apt/lists/*
# Hardened ImageMagick policy for untrusted uploads.
COPY docker/imagemagick-policy.xml /etc/ImageMagick-6/policy.xml
ENV RAILS_ENV=production \
    BUNDLE_DEPLOYMENT=1 \
    BUNDLE_PATH=/usr/local/bundle \
    BUNDLE_WITHOUT="development:test"

FROM base AS build
RUN apt-get update -qq && apt-get install -y --no-install-recommends \
      build-essential git libpq-dev libyaml-dev pkg-config \
    && rm -rf /var/lib/apt/lists/*
COPY Gemfile Gemfile.lock ./
RUN bundle install && rm -rf ~/.bundle "${BUNDLE_PATH}"/ruby/*/cache "${BUNDLE_PATH}"/ruby/*/bundler/gems/*/.git
COPY . .
RUN SECRET_KEY_BASE_DUMMY=1 SECRET_KEY_BASE=dummy DATABASE_URL=postgresql://dummy@localhost/dummy \
    bin/rails assets:precompile && rm -rf tmp/cache

FROM base
COPY --from=build "${BUNDLE_PATH}" "${BUNDLE_PATH}"
COPY --from=build /rails /rails
RUN groupadd --system --gid 1000 rails && \
    useradd rails --uid 1000 --gid 1000 --create-home --shell /bin/bash && \
    mkdir -p log tmp/mails storage public/submissions public/users public/badges && \
    chown -R rails:rails log tmp storage public
USER 1000:1000
ENTRYPOINT ["/rails/bin/docker-entrypoint"]
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s \
  CMD curl -fsS "http://localhost:3000${RAILS_RELATIVE_URL_ROOT}/up" || exit 1
CMD ["bundle", "exec", "puma", "-C", "config/puma.rb"]
