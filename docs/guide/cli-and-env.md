# CLI and environment reference

## CLI commands

Use `facet new` in the directory where you want to create a project. Run app commands in the project root.

| Command | Purpose |
| --- | --- |
| `facet new [name]` | Create a notes app. Choose SQLite or PostgreSQL at the prompt. |
| `facet start` | Link the installed runtime and enable Git hooks after cloning a starter app. |
| `facet dev [port]` | Serve the app at `127.0.0.1:3000` by default and rebuild on edits. |
| `facet build` | Compile the native server and browser assets into `build/`. |
| `facet test [path]` | Run all app tests or pass a path to run one test file. |
| `facet migrate` | Apply pending migrations. See [migration commands](data-and-migrations.md#migrations) for status, rollback and redo. |
| `facet schema install <feature>` | Generate migrations for `jobs`, `sessions`, `rate-limits` or `cache`. |
| `facet js pin <pkg> <range> --path <esm>` | Pin a browser npm package from jsDelivr into `config/javascript.json`. |
| `facet js update <pkg>` | Re-resolve and update a pinned browser package. |
| `facet js unpin <pkg>` | Remove a pinned browser package. |
| `facet lint [paths...]` | Run RuboCop checks without editing files. |
| `facet format [paths...] [--check]` | Format Ruby layout with RuboCop (`--check` reports without editing). |
| `facet runtime-path` | Print the local Facet runtime directory supplied by the CLI. |

## Compiled server commands

Run these commands on the deployment host. The compiled server includes
the migrations, so you can apply them without installing the CLI.

| Command | Purpose |
| --- | --- |
| `./build/server` | Start the HTTP supervisor and workers. |
| `./build/server migrate` | Apply pending migrations. See [all migration commands](data-and-migrations.md#migrations). |
| `./build/server worker` | Start a background job worker. |
| `./build/server jobs list [--failed]` | Print recent completed jobs as JSON. Use `--failed` to list terminal failures. |
| `./build/server jobs prune` | Delete completed jobs older than the retention period. |

## Environment variables

Facet reads the process environment. To load settings from a file, set
[`FACET_ENV_FILE`](data-and-migrations.md#environment-values-and-env-files).
An existing process variable takes precedence, even if its value is empty.

| Variable | Used by | Purpose |
| --- | --- | --- |
| `FACET_ENV` | Server / CLI | Set to `production` when running the compiled release. |
| `FACET_ENV_FILE` | Server / CLI | Explicit path to a `KEY=value` env file (process env takes precedence). |
| `FACET_DATABASE` | Server / CLI | SQLite file path (or `:memory:`) or `postgresql://` / `postgres://` URL. |
| `FACET_SQLITE_SYNCHRONOUS` | Server / Migrations | Override SQLite synchronous mode (defaults to `FULL`). |
| `FACET_BIND` | Server | Address to listen on. |
| `FACET_PORT` | Server | Port to listen on. |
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
| `SPINEL_DIR` | Build | Absolute path to a built Spinel source tree. |
| `WASI_SDK` | Build | Path to the WASI SDK for browser components. The packaged CLI includes the SDK. |
| `SPINEL_WORKERS` | Server | Runtime threads per worker process (defaults to `1`). |
