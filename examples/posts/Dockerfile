ARG FACET_BUILDER_IMAGE=ghcr.io/gosukiwi/facet-builder:2026.11.29
FROM ${FACET_BUILDER_IMAGE} AS build

WORKDIR /source
COPY Gemfile Gemfile.lock package.json package-lock.json ./
RUN BUNDLE_FROZEN=true bundle install \
    && node /usr/local/lib/node_modules/npm/bin/npm-cli.js ci --ignore-scripts --no-audit --no-fund

COPY bin/facet bin/facet
COPY framework/ framework/
COPY examples/posts/ examples/posts/
WORKDIR /source/examples/posts
RUN LANG=C.UTF-8 BUNDLE_FROZEN=true bundle exec ../../bin/facet build

FROM docker.io/library/ubuntu@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates libssl3t64 \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -o 10001 -g 10001 /data
WORKDIR /app
COPY --from=build /source/examples/posts/build/server ./server
COPY --from=build /source/examples/posts/build/assets/ ./assets/
ENV FACET_ENV=production \
    FACET_DATABASE=/data/posts.sqlite3 \
    FACET_BIND=0.0.0.0 \
    FACET_PORT=3000
USER 10001:10001
EXPOSE 3000
ENTRYPOINT ["/app/server"]
