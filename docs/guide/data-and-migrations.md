# Application, data, and migrations

## Application declaration

Declare `Application = Facet::Application.new(...)` in `application.rb`. The `operations:` callable receives a services object with `database`, `jobs`, `cache`, and `mailer` readers. HTTP handler slots and workers use the same bundle API. A fresh database connection is opened for each slot or worker; when configured, jobs use that connection. Sessions and rate limits receive the same services object as the slot's operations.

- `cache: :memory` shares a process-local store across handler slots; `cache: :sql` builds a store on the slot or worker connection, inferring SQLite or PostgreSQL. An omitted cache is `nil`; a custom store can be supplied directly. See [Cache](cache.md).
- `mail:` selects the [mail delivery mode](mail.md#configure-delivery) for `services.mailer`. A custom `mailer:` callable takes no arguments and may return `nil`.
- `jobs:` defines a registry of named background jobs (requires `require "facet/jobs"`). See [Background jobs](jobs.md).
- `database:` supplies an optional factory receiving `(build, args)` that can replace the default connection setup.
- `session:`, `rate_limit_store:`, and `reporting:` configure those features when the app uses them.

Admin commands open only the database. Workers use a separate connection to claim and renew jobs.

## Environment values and env files

Require `facet/environment` and use `Facet::Environment.new` to read the live process environment through `[]` and `fetch`. Pass a hash-like source to the constructor to use different values. `fetch` accepts a default or block, like `ENV.fetch`. Apps choose the variables they need.

Set `FACET_ENV_FILE` in the process environment to explicitly select a file. Relative paths resolve from the command's current directory. With the variable unset, Facet does not look for a file. A missing or malformed selected file fails the command. The CLI reads it before choosing a migration database; the compiled server reads it before application configuration for web, worker, migration, and job commands. `facet dev` passes the selection to its server.

Use one `KEY=value` assignment per line, optionally preceded by `export `. Keys start with an ASCII letter or underscore and contain only ASCII letters, digits, and underscores. Blank lines and lines beginning with `#` are ignored. Values may be empty, unquoted without whitespace, quotes, or `#`, or enclosed in single or double quotes. Quote a literal `#`; a whitespace-separated trailing `#` starts a comment. Quotes preserve their contents literally; there are no escapes, interpolation, or shell execution. The last assignment in the file wins, but a value already in the process environment wins over the file, including an empty value. Facet parses the entire file before adding any values to the environment. Keep files containing credentials out of version control.

## Database connections

By default, applications call `Facet::Database.from_env` for each connection. `FACET_DATABASE` selects a SQLite path (including `:memory:`) or a `postgresql://` / `postgres://` URL. An unset value leaves the database unconfigured (`nil`); an empty value raises an error; unsupported URL schemes are rejected. For standalone use, require `facet/database` and call `Facet::Database.from_env`; it also accepts a custom `environment:`.

Repositories can share `execute(sql, parameters)` and `transaction { ... }`; use `execute(sql, parameters).first` to get the first row or `nil`.

### SQLite

Require `facet/sqlite` and call `Facet::SQLite.open(path)` from a custom database setup. The app chooses its database path and can pass `busy_timeout:` in milliseconds or `synchronous: "NORMAL"`. Facet defaults to a 100 ms lock wait, foreign key enforcement, and `FULL` durability with WAL on patched SQLite engines.

SQLite reads `FACET_SQLITE_SYNCHRONOUS`, defaulting to `FULL`. Set `sqlite_synchronous:` on the application to change that default. `FACET_SQLITE_SYNCHRONOUS` overrides the app default in both startup and native migrations.

The driver retries a busy statement and sleeps through Spinel between attempts, allowing another request slot to run during that sleep. SQLite still allows one writer at a time, and a request reports the database error if its lock wait expires.

### PostgreSQL

Require `facet/postgres` and call `Facet::Postgres.open(url)`. PostgreSQL SQL uses `$1`, `$2`, and so on for parameters. The PostgreSQL adapter returns rows as arrays of text values, with SQL `NULL` represented by `nil`. Its `transaction` commits when the block completes, rolls back on failure, and returns the block's value.

PostgreSQL connections default to TLS `verify-full` in development and production, verifying the server certificate and hostname. Supply a CA bundle with standard PEM `BEGIN CERTIFICATE` entries using `sslrootcert=/path/to/ca.crt`. The only supported `sslmode` values are `verify-full` and `disable`. Use `?sslmode=disable` only for a trusted local server without TLS.

When running Facet from an MRI tool with `PGSERVICE` set, unset it and supply the PostgreSQL URL in `FACET_DATABASE`.

## Migrations

Put SQL migrations in `migrations/` using `NNN_name.up.sql` and optional `NNN_name.down.sql` pairs, such as `001_create_posts.up.sql` and `001_create_posts.down.sql`. Each app targets a single database engine. `facet build` checks the names and embeds the SQL into `build/server` in numeric order. Use a unique version number for each migration, including when numbers have different amounts of zero padding.

Build before migrating whenever you add or edit migrations, then run `facet migrate [up | down [steps] | redo [steps] | status]` from the app directory (`up` is the default; `down` and `redo` default to 1 step). `status` lists each migration's version, name, applied state, and whether a `.down.sql` file is present.

- **From source (SQLite and PostgreSQL)**: Configure `FACET_DATABASE` (or `FACET_ENV_FILE`) and run `facet build && facet migrate`. `facet migrate` delegates to `./build/server migrate`.
- **Deployed releases and containers (SQLite and PostgreSQL)**: Run `./build/server migrate [up | down [steps] | redo [steps] | status]` (or `docker run --rm ... my-app migrate`) with the app's database configuration before starting the server.

Each migration and its version record commit together in `facet_schema_migrations`. After repairing a failed migration, rebuild (`facet build`) and run the command again. The SQLite runner uses an immediate transaction for each migration step, reads migration history under the write lock, and uses SQLite's authorizer to block transaction control, savepoints, and attaching or detaching databases during migration SQL. The PostgreSQL runner serializes migrations with an advisory lock and executes each migration step in a transaction inside a `DO` block to forbid migration-level `COMMIT` and `ROLLBACK`.
