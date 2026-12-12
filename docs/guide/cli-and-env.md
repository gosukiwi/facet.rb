# CLI and environment reference

## CLI commands

Run `facet` commands from the app directory (or use `bundle exec facet` when running from a framework checkout):

| Command | Purpose |
| --- | --- |
| `facet new [name]` | Create a starter app (prompts for name and SQLite vs. PostgreSQL). |
| `facet start` | Link the installed runtime and enable Git hooks after cloning a starter app. |
| `facet dev [port]` | Serve the app (default `127.0.0.1:3000`) and rebuild on edits. |
| `facet build` | Compile the native server and browser assets into `build/`. |
| `facet test [path]` | Run operation, route, and component tests (or a single file). |
| `facet migrate [up \| down [n] \| redo [n] \| status]` | Apply, roll back, or inspect database migrations (`up` is default). |
| `facet schema install <feature>` | Generate migrations for `jobs`, `sessions`, or `rate-limits`. |
| `facet js pin <pkg> <range> --path <esm>` | Pin a browser npm package from jsDelivr into `config/javascript.json`. |
| `facet js update <pkg>` | Re-resolve and update a pinned browser package. |
| `facet js unpin <pkg>` | Remove a pinned browser package. |
| `facet lint [paths...]` | Run RuboCop checks without editing files. |
| `facet format [paths...] [--check]` | Format Ruby layout with RuboCop (`--check` reports without editing). |
| `facet runtime-path` | Print the local Facet runtime directory supplied by the CLI. |

In a deployed release, `./build/server` also supports:

- `./build/server` — Start the HTTP supervisor and workers.
- `./build/server migrate [up | down [n] | redo [n] | status]` — Run embedded SQLite migrations.
- `./build/server worker` — Run the background job worker process.
- `./build/server jobs list [--failed]` — Print recent completed (or terminally failed) jobs as JSON.
- `./build/server jobs prune` — Delete old completed job rows according to retention settings.

## Environment variables

| Variable | Used by | Purpose |
| --- | --- | --- |
| `FACET_ENV` | Server / CLI | Set to `production` when running the compiled release. |
| `FACET_ENV_FILE` | Server / CLI | Explicit path to a `KEY=value` env file (process env takes precedence). |
| `FACET_DATABASE` | Server / CLI | SQLite file path (or `:memory:`) or `postgresql://` / `postgres://` URL. |
| `FACET_SQLITE_SYNCHRONOUS` | Server / Migrations | Override SQLite synchronous mode (defaults to `FULL`). |
| `FACET_BASE_PATH` | Server | Mount prefix (`/` default, or `/my-app` without trailing slash). |
| `FACET_ORIGIN` | Server | Public scheme, host, and optional port for Origin checks and `Secure` cookies. |
| `FACET_MAIL_FROM` | Mailer | Override the default sender address at first delivery. |
| `FACET_MAIL_PREVIEW_DIR` | Mailer | Override the `tmp/mail` preview directory. |
| `SMTP_*` | Mailer | SMTP relay settings when `mail: { mode: :smtp }` is configured. |
| `FACET_JOBS_POLL_SECONDS` | Worker | Seconds to wait before polling again when no job is ready (default `1`). |
| `FACET_JOBS_LEASE_SECONDS` | Worker | Seconds a worker can hold a job claim without renewing (default `60`). |
| `FACET_JOBS_RENEW_SECONDS` | Worker | Seconds between lease renewals (default `15`). |
| `FACET_BROWSER` | `facet test` | Set to `chrome` for headless Chrome/Chromium component tests (default Safari). |
| `FACET_WEBDRIVER` | `facet test` | Path to a WebDriver executable (e.g., Safari Technology Preview `safaridriver`). |
| `FACET_WEBDRIVER_URL` | `facet test` | Connect to an already running local WebDriver (`http://127.0.0.1:PORT`). |
| `SPINEL_WORKERS` | Server | Runtime threads per worker process (defaults to `1`). |
