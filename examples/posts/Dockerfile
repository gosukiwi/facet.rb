FROM docker.io/library/node@sha256:8e12e31d005d7c14673383bdc64449a483168ec397230792c493fce5c28013e8 AS node
FROM docker.io/library/ubuntu@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391 AS ubuntu

FROM ubuntu AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
      binutils ca-certificates curl gcc git libc6-dev libcrypt-dev libsqlite3-dev libssl-dev make pkg-config unzip xz-utils \
    && rm -rf /var/lib/apt/lists/*
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm

ENV PATH="/opt/portable-ruby/4.0.7/bin:${PATH}" \
    SPINEL_DIR=/opt/spinel \
    WASI_SDK=/opt/wasi-sdk \
    FACET_SQLITE_LIBDIR=/opt/sqlite
WORKDIR /opt
RUN set -eu; \
    fetch() { \
      url=$1 file=$2 sha=$3; shift 3; \
      curl -fsSL --retry 3 "$@" "$url" -o "$file"; \
      printf '%s  %s\n' "$sha" "$file" | sha256sum --check; \
    }; \
    ruby_sha=bf2a9bf102694d40084ed436b06a1566dded60a519f4d1879c90c81046e11081; \
    token=$(curl -fsSL --retry 3 'https://ghcr.io/token?scope=repository:homebrew/core/portable-ruby:pull' | \
      node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(0)).token)'); \
    fetch "https://ghcr.io/v2/homebrew/core/portable-ruby/blobs/sha256:$ruby_sha" \
      ruby.tar.gz "$ruby_sha" -H "Authorization: Bearer $token"; \
    fetch https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-34/wasi-sdk-34.0-x86_64-linux.tar.gz \
      wasi.tar.gz b761e3a0721dbae9c09a0059e5fdb2bf917d1b4a8a7b430fb3b5aafb0984b2c4; \
    fetch https://github.com/matz/spinel/releases/download/2026.11.29/spinel-2026.11.29.tar.xz \
      spinel.tar.xz f596b6ffeac0dc0bca79830288774e0faa8102af7b8bb9723055ecb3c0647f8f; \
    tar -xzf ruby.tar.gz; \
    mkdir "$WASI_SDK" "$SPINEL_DIR"; \
    tar -xzf wasi.tar.gz --strip-components=1 -C "$WASI_SDK"; \
    tar -xJf spinel.tar.xz --strip-components=1 -C "$SPINEL_DIR"; \
    rm ruby.tar.gz wasi.tar.gz spinel.tar.xz

RUN make -C "$SPINEL_DIR" -j2 && make -C "$SPINEL_DIR" -j2 wasm-rt
COPY packaging/build-sqlite /tmp/build-sqlite
RUN /tmp/build-sqlite "$FACET_SQLITE_LIBDIR"

WORKDIR /source
COPY Gemfile Gemfile.lock package.json package-lock.json ./
RUN BUNDLE_FROZEN=true bundle install \
    && node /usr/local/lib/node_modules/npm/bin/npm-cli.js ci --ignore-scripts --no-audit --no-fund

COPY bin/facet bin/facet
COPY framework/ framework/
COPY examples/posts/ examples/posts/
WORKDIR /source/examples/posts
RUN LANG=C.UTF-8 BUNDLE_FROZEN=true bundle exec ../../bin/facet build

FROM ubuntu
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
