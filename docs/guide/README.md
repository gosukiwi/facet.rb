# Facet.rb guides

## Introduction

- [Getting started](getting-started.md) walks you through installing Facet and running a notes app with SQLite.
- [App architecture](app-architecture.md) follows a note submission and shows where to change the code.

## Build an app

- [Routing and HTTP](routing.md) explains how pages and handlers receive requests.
- [Views and browser components](views-and-browser.md) covers RBX, CSS Modules and browser events.
- [Operations](operations.md) shows how to validate a note and test the rule without a server.
- [Repositories](repositories.md) explains how the [posts app](../../examples/posts/README.md) reads posts and saves accounts.
- [Data and migrations](data-and-migrations.md) explains how to connect SQLite or PostgreSQL and change your schema.

## Feature guides

- [Sessions and security](sessions-and-security.md) covers cookies, flash messages and rate limits.
- [OAuth](oauth.md) walks through sign-in with Google.
- [Cache](cache.md) compares process memory with a shared database cache.
- [Background jobs](jobs.md) explains how to queue work and run workers.
- [Mail](mail.md) shows how to preview messages and send them over SMTP.

## Run an app

- [Testing and deployment](testing-and-deploy.md) covers operation tests, route tests, browser tests and production builds.
- [Reporting](reporting.md) shows how to trace requests and investigate failed jobs.

## Reference

- [CLI commands and environment variables](cli-and-env.md)
- [Glossary](../../GLOSSARY.md)
- [Framework internals for contributors](../internals/README.md)
