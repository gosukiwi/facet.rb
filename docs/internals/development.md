# Development and testing

## Checkout setup

From a framework checkout with Node.js 20+ and CRuby 3.4+:

```sh
bundle install
npm ci
export PATH="$PWD/bin:$PATH"
```

`npm ci` installs the native Lightning CSS compiler on Apple Silicon macOS and Linux (x86-64 and ARM64) (used by CSS Modules tests) and browser test dependencies.

Run `git config --local core.hooksPath .githooks` once per clone to enable the pre-push hook. It runs `facet format --check` and `facet lint` for the framework and posts app, leaving files untouched and stopping the push if any check fails.

### Toolchain and database overrides

- **Spinel**: Use the pinned installed Spinel with `spin` and `spinel` on `PATH`, or set `SPINEL_DIR` to the root of a built Spinel checkout (`make deps`, `make`, and `make wasm-rt`). Export `WASI_SDK` with the absolute path to the SDK to check WASM reuse and invalidation with the pinned toolchain.
- **SQLite (Linux)**: A source checkout can build the static SQLite archive with a C compiler, `ar`, `curl`, `sha256sum`, and `unzip`:

  ```sh
  packaging/build-sqlite "$PWD/build/sqlite"
  export FACET_SQLITE_LIBDIR="$PWD/build/sqlite"
  ```

  `FACET_SQLITE_LIBDIR` takes precedence over the packaged archive. Point it at a directory containing a target-compatible `libsqlite3.a`. Facet gives the native linker a temporary search directory containing only that archive. Without an override or packaged archive, Spinel uses its normal SQLite library resolution, including on macOS.
- **PostgreSQL**: Set `FACET_TEST_PG_URL` to a disposable PostgreSQL server (use a role that can create databases for the background job fixture).

Run app commands from an app directory with `bundle exec facet`, for example `bundle exec facet build` followed by `bundle exec facet migrate`. The [posts example](../../examples/posts/README.md) in the checkout already declares the local runtime.

## Running tests and verification

Run `bundle exec bin/test` (or `bin/test`) for framework tests. The suite uses temporary app fixtures to exercise RBX compilation, route generation, HTTP request handling, and client instance state without starting the example app.

- Set `SPINEL_DIR` to enable native integration tests for migrations, background jobs, `facet test`, and the production server.
- Set `FACET_TEST_PG_URL` to enable PostgreSQL integration tests.
- For compiler or browser changes, also build `examples/posts/` with the pinned Spinel toolchain and check in Safari that initial HTML is correct, each field updates on its own, and typing keeps focus and the caret.

### How app tests reuse builds

Route tests build one executable per run. Isolated servers reuse it with separate temporary databases and processes.

Operation tests also build one executable per run. A generated entry point reads the internal `FACET_OPERATION_TEST_FILE` environment variable and loads the selected test with `require_relative` in a fresh process. Inheriting the selector lets a test re-execute `$PROGRAM_NAME` with its own `ARGV`.

Spinel uses one static class table. Facet follows literal relative imports within `test/` to find conflicting helper declarations. It stages copies of affected files and their importers in the temporary workspace. The copies preserve `__FILE__`, `__dir__`, and `__LINE__`, identify the original path in diagnostics, and redirect imports to staged copies where needed.

Facet treats `class TestHelpers::Fixture` and a class nested inside `module TestHelpers` as the same constant path. Relative declarations use their lexical scopes, including namespaces declared in support files. A leading `::` starts lookup at the root. Facet renames the conflicting helper within its namespace, preserving methods on the enclosing module.

The runner follows statically declared superclasses and literal module inclusions to resolve inherited helpers. When a lookup depends on whether an `include` has run, generated code records its completion on the owner and checks that state when reading the constant. This lets the same callback run before and after the inclusion.

## Linting and formatting

Run RuboCop checks from the checkout:

```sh
bundle exec bin/facet lint framework
bundle exec bin/facet format framework
```

For the posts app, run `bundle exec ../../bin/facet lint` or `bundle exec ../../bin/facet format` from `examples/posts/`. Both configurations use stock rules and exclude generated `build/` and `vendor/` directories.

- `facet lint` reports offenses without changing files.
- `facet format` writes safe layout corrections (`--check` reports layout offenses without editing).
- Paths beginning with `-` must be written with a `./` prefix. RuboCop's `.rubocop` options files are rejected; configure rules in `.rubocop.yml`.

The packaged Facet CLI includes RuboCop and its dependencies, so standalone apps can run `facet lint` and `facet format` without installing Ruby or Bundler.
