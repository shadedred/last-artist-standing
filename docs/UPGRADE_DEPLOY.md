# Rails 8 upgrade — one-shot deploy runbook

Upgrade: Ruby 3.1.4 → 4.0.10, Rails 6.1.7 → 8.1.4, Postgres → 19 (tested on 12 and 19),
Puma 4 → 8, CarrierWave 3.1, Sentry 7, JWT 3, rack-cors 3. Heroku-specific pieces
(`rails_12factor`, Procfile-only boot) are replaced by a self-contained Docker image.

The regression oracle is `spec/integration/` (~700 full-stack request specs that pinned the
pre-upgrade behaviour, written and verified against Rails 6.1 before any upgrade work).
Run everything with `bin/docker-test` (Docker/Linux), `POSTGRES_VERSION=12|19`.

## What the deploy does NOT need

- **No database migrations.** The schema is unchanged. Verified by loading the old
  `db/schema.rb` and the regenerated Rails 8 one into empty databases and diffing every
  column (type, precision, nullability, default), index and constraint: identical.
  `db/schema.rb` only changed format (`ActiveRecord::Schema[8.1]`, implicit precision 6).
- **No data backfills.** Upload storage paths (CarrierWave `store_dir`) are unchanged and
  pinned by specs, so existing S3 objects keep resolving.

## What MUST be carried over

| Setting | Why |
|---|---|
| `SECRET_KEY_BASE` — same value as today | Session cookies are encrypted with it. A new value logs everyone out. |
| `DATABASE_URL` | unchanged |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_REGION`, `AWS_S3_BUCKET` | uploads (fog/S3) |
| `SENDGRID_USERNAME`, `SENDGRID_PASSWORD`, `SENDGRID_DOMAIN` | mail + mailer link host |
| `SENTRY_DSN`, `DAD_DOMAIN`, `BLOCK_HEROKU`, `DISABLE_REGISTRATION`, `MODERATOR_APPLICATIONS_DEADLINE`, `X_AUTH_HOST`, `X_AUTH_SECRET` | feature flags, unchanged semantics |
| `WEB_CONCURRENCY`, `RAILS_MAX_THREADS`, `PORT` | Puma sizing |

`RAILS_SERVE_STATIC_FILES` / `RAILS_LOG_TO_STDOUT` are no longer needed: the app always
serves its own assets and logs to STDOUT (what `rails_12factor` used to force).

Cookie compatibility is pinned in `config/application.rb` (JSON serializer, SHA1 key
derivation, legacy cookie encryption, no cookie metadata) and proven by
`spec/integration/session_continuity_spec.rb`, which replays a session cookie minted by the
Rails 6.1 app. Don't change those settings in the same deploy.

`config.load_defaults` is intentionally not called (the app never called it). Account
deletion feedback relies on optional `belongs_to`; adopt newer defaults one at a time later.

## New, opt-in environment variables (defaults keep production behaviour)

| Variable | Effect |
|---|---|
| `RAILS_RELATIVE_URL_ROOT=/path` | serve the app under a sub-path (staging copies) |
| `CARRIERWAVE_STORAGE=file` | store uploads on local disk instead of S3 (mount `public/submissions`, `public/users`, `public/badges`) |
| `MAIL_DELIVERY_METHOD=file` | write mail to `tmp/mails` instead of SendGrid |
| `RAILS_LOG_LEVEL` | default `debug` (as before) |
| `SKIP_DB_PREPARE=1` | don't run `db:prepare` in the container entrypoint |

Health check: `GET /up` (200 when the app boots and reaches the DB). Excluded from the
HTTPS redirect so a load balancer can probe over HTTP.

## Deploy steps (AWS or any container host)

1. Build: `docker build -t last-artist-standing:<git-sha> .` (multi-stage, assets precompiled
   in the image, runs as uid 1000). Push to the registry (e.g. ECR).
2. Postgres 19: either `pg_upgrade` the existing cluster, or for a managed move
   `pg_dump -Fc` from the old DB → `pg_restore` into the new one during a short write freeze.
   The app also runs fine against the old Postgres, so the DB move can happen before or after
   the app deploy.
3. Release: start the container with the env above. The entrypoint runs `rails db:prepare`
   (no-op: nothing pending). The nightly job is unchanged:
   `bin/rails dad_tasks:rollover_script` at 00:00 UTC (e.g. ECS scheduled task / cron).
4. Smoke: `/up` 200, log in with an existing session (should stay logged in), view home,
   submit a drawing, check an image URL from before the deploy still loads.
5. Rollback: redeploy the previous image. Nothing in the DB or cookies changed, so the
   old app reads everything the new one wrote.

## Behaviour changes (intentional)

Bugs whose failure mode changed under Rails 8 were fixed rather than re-pinned (each was a
500 in production):

- `render_not_found` pointed at `/public/404.html` (filesystem root) and raised
  `ArgumentError`; it now returns the real 404 page (unknown user on email verification,
  missing comment/submission/thread targets, missing moderator application as admin).
- Wrong/missing "old password" on profile update and account deletion raised `FrozenError`;
  the forms now re-render with "Invalid password." / "Invalid Password".

All other known bugs are still pinned as-is (search the specs for `PINNED BUG`) so they can be
fixed deliberately, one at a time.

## Front-end

- CoffeeScript converted to plain JS (behaviour preserved). Uglifier → Terser.
- sassc/libsass → Dart Sass (`dartsass-sprockets`). Compiled CSS was diffed rule-by-rule
  against the pre-upgrade build: differences are colour rounding (±1/255), formatting, and
  one `@extend` scoping change compensated in `pages.scss`.
- jQuery 1.12.4 → 3.7.1 (jquery-rails `jquery3`), jquery_ujs → Rails' own rails-ujs.
- Bootstrap 4.6.2 → 5.3.8 and Popper 1.16 → 2.11.8, vendored in `vendor/assets`. Views migrated
  (data-bs-*, spacing/text utilities, form-group → mb-3, custom-select → form-select,
  btn-close, jumbotron → utilities). `_bootstrap_variables.scss` / `_bootstrap4_compat.scss`
  restore BS4 defaults so pages look the same (before/after screenshots: 0.02–1.7% pixel diff).
- Font Awesome 4.7 → 6.7.2 (+ v4 shims, so `fa fa-*` classes keep working; icon shapes differ slightly).
- Unused vendored Paper Kit theme assets removed.

## Routing

`config/routes.rb` is now resourceful (concerns for `mod_action` and nested comments).
The route table (verb, path, controller#action) is byte-identical to before; some routes
gained names (`mod_action_submission_path`, `join_house_path`, …). Hardcoded `"/..."` URLs in
views/controllers/JS were replaced with route helpers / `appRoot()`, which is what makes
sub-path serving work; `spec/integration/subpath_spec.rb` guards it.

## Staging copy under a sub-path

Any Docker host can run a throwaway copy next to other sites: start the image with
`RAILS_RELATIVE_URL_ROOT=/your-path`, `CARRIERWAVE_STORAGE=file` and `MAIL_DELIVERY_METHOD=file`
plus a Postgres container, and point a reverse proxy at it. The reverse proxy must forward
`X-Forwarded-Proto: https` and must not strip the `Referer` header (`redirect_back` relies on it).
Seed it with `bin/rails dad_tasks:update_database dad_tasks:update_patch_notes`; the bundled
challenge data ends in 2022, so also create a seasonal challenge covering today.

## Security fixes (Dec 2026 audit)

Pinned by `spec/integration/security_spec.rb` plus the updated upload/password-reset specs.

- **Reflected XSS on `/leaving_dad`**: `external_link` was put straight into the Continue
  link's `href`, so `?external_link=javascript:...` ran script on click. Only http(s) URLs are
  linked now; anything else is shown as text.
- **Uploads**: the extension allowlist was never enforced (protected method with the old
  `whitelist` name), so any file was accepted. Uploads now must have an allowed extension
  *and* image content (magic bytes: PNG/APNG, JPEG, GIF, WebP, AVIF). **WebP and AVIF are
  newly supported.** Previously-stored files are untouched and still served.
- **ImageMagick hardening** (`docker/imagemagick-policy.xml`, installed by both Dockerfiles):
  only raster coders the app accepts; SVG/MVG/MSL/PS/PDF/URL/TEXT and all delegates
  disabled ("ImageTragick"); memory/area/size limits against decompression bombs.
  **Hosts that don't use these images must install the same policy.**
- **Path traversal via username**: upload directories include the username; `.`/`..` path
  segments are now neutralised. All other names map to the same paths as before.
- **SQL**: every interpolated SQL fragment now uses bind parameters (values were integers/
  dates from the DB, so not directly exploitable, but no longer one refactor away from it).
  Ban checks keep their exact day-boundary semantics.
- **Open redirects**: `action_on_open_redirect = :raise` is set; `redirect_back` ignores foreign
  Referers. The two intentional cross-host redirects (domain canonicalisation and the
  validated x-site-auth return) opt in with `allow_other_host: true`.
- **Badge popovers** (rendered as HTML by Bootstrap) now escape the creator-chosen badge name.
- **Markdown** renders with Redcarpet `safe_links_only` (no `javascript:`/`data:` links).
- **Password reset links are single-use** (the digest is cleared after a successful reset).
