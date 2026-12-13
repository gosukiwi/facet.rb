# Application, data, and migrations

## Application declaration

Define `Application` in `application.rb`. Facet calls [`operations:`](operations.md#set-up-requestoperations) with
a services object that exposes `database`, `jobs`, `cache` and `mailer`.

Each HTTP handler slot and worker gets a fresh database connection. Jobs
enqueued by an operation use that connection. Sessions and rate limits use
the same services as the slot's operations.

- `cache: :memory` shares a process-local store across handler slots. `cache: :sql` builds a store on the slot or worker connection, inferring SQLite or PostgreSQL. If you omit `cache:`, the value is `nil`. You can also supply a custom store. See [Cache](cache.md).
- `mail:` selects the [mail delivery mode](mail.md#configure-delivery) for `services.mailer`. A custom `mailer:` callable takes no arguments and may return `nil`.
- `jobs:` defines a registry of named background jobs (requires `require "facet/jobs"`). See [Background jobs](jobs.md).
- `database:` supplies an optional factory receiving `(build, args)` that can replace the default connection setup.
- `session:`, `rate_limit_store:`, and `reporting:` configure those features when the app uses them.

Admin commands open only the database. Workers use a separate connection to claim and renew jobs.

## Environment values and env files

Require `facet/environment` and use `Facet::Environment.new` to read the live process environment through `[]` and `fetch`. Pass a hash-like source to the constructor to use different values. `fetch` accepts a default or block, like `ENV.fetch`. Apps choose the variables they need.

Set `FACET_ENV_FILE` in the process environment to explicitly select a file. Relative paths resolve from the command's current directory. With the variable unset, Facet does not look for a file. A missing or malformed selected file fails the command. The CLI reads it before choosing a migration database. The compiled server reads it before application configuration for web, worker, migration, and job commands. `facet dev` passes the selection to its server.

Keep files that contain credentials out of version control. Facet parses
the entire file before it sets any values.

- Write one `KEY=value` per line. You can start a line with `export `. Facet ignores blank lines and lines that start with `#`.
- Start keys with an ASCII letter or underscore. Use ASCII letters, digits and underscores for the rest.
- Leave a value empty or put it in single or double quotes. Unquoted values cannot contain whitespace, quotes or `#`. A space followed by `#` starts a comment.
- Facet treats quoted text literally. It does not expand variables, process escapes or run shell commands.
- The last assignment in the file wins. An existing process variable takes precedence over the file, even when the variable is empty.

## Database connections

Facet calls `Facet::Database.from_env` for each connection. Set
`FACET_DATABASE` to a SQLite path, `:memory:` or a PostgreSQL URL starting
with `postgresql://` or `postgres://`. If you omit the variable, the database
is `nil`. An empty value or unsupported URL scheme raises an error.

For standalone use, require `facet/database` and call
`Facet::Database.from_env`. Pass `environment:` to supply your own settings.

Both adapters support `execute(sql, parameters)` and `transaction { ... }`.
Use `execute(sql, parameters).first` to get the first row or `nil`.

See [Repositories](repositories.md) for an example that converts a row into a Ruby object.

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

Set `FACET_DATABASE` directly or through `FACET_ENV_FILE`. After you add or
edit a migration, run `facet build && facet migrate` in the app directory.
In a deployed release, run `./build/server migrate` before starting the server.
Both commands use the SQL in the compiled binary.

| Command | Effect |
| --- | --- |
| `facet migrate` or `facet migrate up` | Apply pending migrations. |
| `facet migrate status` | List versions, names, applied state and whether each migration has a rollback file. |
| `facet migrate down [steps]` | Roll back the last migration or the number of steps you specify. |
| `facet migrate redo [steps]` | Roll back and reapply one migration by default. |

The compiled server accepts the same subcommands and step counts.

Each migration and its version record commit together in `facet_schema_migrations`. After repairing a failed migration, rebuild (`facet build`) and run the command again. The SQLite runner uses an immediate transaction for each migration step, reads migration history under the write lock, and uses SQLite's authorizer to block transaction control, savepoints, and attaching or detaching databases during migration SQL. The PostgreSQL runner serializes migrations with an advisory lock and executes each migration step in a transaction inside a `DO` block to forbid migration-level `COMMIT` and `ROLLBACK`.
