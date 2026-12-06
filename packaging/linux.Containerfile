FROM docker.io/library/node@sha256:8e12e31d005d7c14673383bdc64449a483168ec397230792c493fce5c28013e8 AS node
FROM docker.io/library/ubuntu@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391

RUN apt-get update && apt-get install -y --no-install-recommends binutils ca-certificates curl gcc libc6-dev make unzip \
    && rm -rf /var/lib/apt/lists/*
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
