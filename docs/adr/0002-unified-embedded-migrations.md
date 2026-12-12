# Unified embedded migrations in the compiled server binary

Both SQLite and PostgreSQL embed `migrations/*.sql` into the compiled `server` binary (`server migrate`), rather than embedding only SQLite migrations and running PostgreSQL migrations from source. `BuildServerEntry` compiles the ordered `.up.sql` and optional `.down.sql` pairs from `migrations/` into the native entry point, `Facet::Migrations` dispatches `server migrate` to `Facet::SQLiteMigrations` or `Facet::PostgresMigrations` over the app's configured database connection, and `facet migrate` delegates both engines to `./build/server migrate`.

## Considered options

- Run PostgreSQL migrations from source via CRuby and `libpq`: Rejected because it split the developer and deployment workflow between engines, forced PostgreSQL deployments to keep `migrations/` and a CRuby/`libpq` toolchain alongside the target database instead of running migrations from the release binary or container image, and bypassed the compiled app's `Application.new(database: ...)` setup.

## Consequences

- SQLite and PostgreSQL share one workflow: `facet build && facet migrate` from source, and `./build/server migrate` or `docker run --rm ... my-app migrate` in deployed releases and containers.
- `facet build` is required before `facet migrate` for both engines so new or edited `migrations/*.sql` files are embedded into `build/server`.
- Runtime containers and deployed releases are self-contained (`build/server` and `build/assets/`) without CRuby, `libpq`, or `migrations/` on disk.
- Custom `database:` factories on `Facet::Application` are honored during `server migrate` for both engines.
