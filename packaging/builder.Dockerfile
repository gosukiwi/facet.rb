FROM docker.io/library/node@sha256:115c0283a4266dd3efe6c0cd3841738842d8fd66fb8b4fd2eebbaee2ff7d27b8 AS node
FROM docker.io/library/ubuntu@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391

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
    case "$(uname -m)" in \
      x86_64) \
        ruby_sha=bf2a9bf102694d40084ed436b06a1566dded60a519f4d1879c90c81046e11081; \
        wasi_arch=x86_64-linux; \
        wasi_sha=b761e3a0721dbae9c09a0059e5fdb2bf917d1b4a8a7b430fb3b5aafb0984b2c4; \
        ;; \
      aarch64|arm64) \
        ruby_sha=c9b75dd6bd9578921f3ce739dacae8866698c3399c0f83574a5d5fadda2aab2d; \
        wasi_arch=arm64-linux; \
        wasi_sha=f7e243dff54d60bcc576e94d6166b69f410f2500ae4a9ceef34315be10e77971; \
        ;; \
      *) echo "Unsupported Linux architecture: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    token=$(curl -fsSL --retry 3 'https://ghcr.io/token?scope=repository:homebrew/core/portable-ruby:pull' | \
      node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(0)).token)'); \
    fetch "https://ghcr.io/v2/homebrew/core/portable-ruby/blobs/sha256:$ruby_sha" \
      ruby.tar.gz "$ruby_sha" -H "Authorization: Bearer $token"; \
    fetch "https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-34/wasi-sdk-34.0-$wasi_arch.tar.gz" \
      wasi.tar.gz "$wasi_sha"; \
    fetch https://github.com/matz/spinel/releases/download/2026.11.29/spinel-2026.11.29.tar.xz \
      spinel.tar.xz f596b6ffeac0dc0bca79830288774e0faa8102af7b8bb9723055ecb3c0647f8f; \
    tar -xzf ruby.tar.gz; \
    mkdir "$WASI_SDK" "$SPINEL_DIR"; \
    tar -xzf wasi.tar.gz --strip-components=1 -C "$WASI_SDK"; \
    tar -xJf spinel.tar.xz --strip-components=1 -C "$SPINEL_DIR"; \
    rm ruby.tar.gz wasi.tar.gz spinel.tar.xz

RUN jobs=$(nproc) && make -C "$SPINEL_DIR" -j"$jobs" && make -C "$SPINEL_DIR" -j"$jobs" wasm-rt
COPY packaging/build-sqlite /tmp/build-sqlite
RUN /tmp/build-sqlite "$FACET_SQLITE_LIBDIR" && rm /tmp/build-sqlite

LABEL org.opencontainers.image.description="Facet.rb Linux builder with pinned Portable Ruby 4.0.7, WASI SDK 34.0, Spinel 2026.11.29, and static SQLite 3.54.1"
