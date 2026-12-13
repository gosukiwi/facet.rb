# Facet.rb Guide

Documentation for building web applications with Facet.rb.

## Core guides

1. [Getting started](getting-started.md): Install the CLI and Spinel, create an app, and run the dev server.
2. [Routing and HTTP](routing.md): File router, pages, layouts, metadata, error views, `Facet.path`, `Link`, `SETTINGS`, and middleware.
3. [Views, CSS, and browser components](views-and-browser.md): Server RBX, CSS Modules, `.client.rbx` components, events, forms, component requests, pinned JavaScript packages, JS interop, and JavaScript adapters.
4. [Application, data, and migrations](data-and-migrations.md): `Facet::Application`, environment files, SQLite and PostgreSQL connections, and SQL migrations.
5. [Sessions, flash, cookies, and rate limits](sessions-and-security.md): Cookies, durable sessions, flash notices, and rate limiting.
6. [Testing and deployment](testing-and-deploy.md): Operation, route, and browser component tests, production builds, and mounted deployments.

## Feature guides

- [Cache](cache.md): In-memory and shared SQL caches.
- [Background jobs](jobs.md): Database-backed jobs and worker processes.
- [Mail](mail.md): Plain-text and RBX HTML mail with local previews or SMTP delivery.
- [OAuth authorization](oauth.md) for server-side authorization code flows.
- [Reporting](reporting.md): Structured JSON logs, request IDs, and error reporters.

## Reference and examples

- [CLI and environment reference](cli-and-env.md): All `facet` commands and environment variables.
- [Framework glossary](../../GLOSSARY.md): Terminology used across Facet.rb.
- [Posts example](../../examples/posts/README.md): A complete consumer application.
- [Framework internals](../internals/README.md): Contributor and architecture documentation.
