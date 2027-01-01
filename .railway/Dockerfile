# Railway preview image. Caddy authenticates requests before they reach private Puma.
FROM ruby:4.0.10
RUN apt-get update -qq && apt-get install -y --no-install-recommends \
      postgresql-client poppler-utils libvips strace \
      libpoppler-glib-dev libgirepository1.0-dev libcairo2-dev pkg-config \
    && curl -fsSL https://deb.nodesource.com/setup_24.x | bash - && apt-get install -y nodejs \
    && corepack enable && rm -rf /var/lib/apt/lists/*
WORKDIR /app
ENV BUNDLE_PATH=/usr/local/bundle BUNDLE_JOBS=4 RAILS_ENV=development COREPACK_ENABLE_DOWNLOAD_PROMPT=0
COPY Gemfile Gemfile.lock .ruby-version ./
RUN bundle install
COPY package.json yarn.lock ./
RUN yarn install --frozen-lockfile --ignore-engines
COPY . .
# Webpack, PostCSS and the Ruby caches have independent inputs. Wait for both
# bundles before Sprockets fingerprints them. A missing trace only skips prefetch.
ENV EXCLUDE_PRY=true
RUN set -e; \
    yarn build & js=$!; \
    yarn build:css & css=$!; \
    bundle exec bootsnap precompile --gemfile app/ lib/ config/; \
    bash .railway/boot-files.sh || echo "No boot file list, skipping prefetch"; \
    wait "$js"; wait "$css"
RUN ruby -r/app/.railway/preload.rb .railway/cache_assets.rb && rm -rf tmp/cache/assets
CMD ["/app/.railway/run.sh"]
