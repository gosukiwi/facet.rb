# Getting started

## Install the CLI and Spinel

Facet CLI 0.1.0 supports Apple Silicon macOS and Linux (x86_64 and ARM64/aarch64) with glibc 2.39 or newer. Install the current release with:

```sh
curl -fsSL https://raw.githubusercontent.com/gosukiwi/facet.rb/main/install.sh | bash
```

To pin this release, use `curl -fsSL https://raw.githubusercontent.com/gosukiwi/facet.rb/main/install.sh | bash -s -- 0.1.0`. The installer verifies the release archive, installs Ruby, RuboCop, the PostgreSQL gem, browser libraries, and the cross compiler, then puts the `facet` launcher in `~/.local/bin`. You can also download a release archive and extract it yourself. See [packaging the CLI](../internals/distribution.md) for source builds, or [local checkout development](../internals/development.md) if working from a framework checkout.

Add the launcher directory to your `PATH`:

```sh
export PATH="$HOME/.local/bin:$PATH"
```

Compilation requires a UTF-8 locale. On minimal Ubuntu, run `export LC_ALL=C.UTF-8`. On macOS, if needed, run `export LC_ALL=en_US.UTF-8`.

Before creating an app, install Git and the native build tools. On Debian or Ubuntu, run:

```sh
sudo apt install build-essential pkg-config libsqlite3-dev libssl-dev
```

On macOS, install the Command Line Tools and OpenSSL 3. Download and unpack the source archive for [Spinel 2026.11.29](https://github.com/matz/spinel/releases/tag/2026.11.29), then follow the [pinned Spinel build instructions](https://github.com/matz/spinel/blob/2026.11.29/README.md). From its source directory, build and install it with the bundled WASI SDK:

```sh
facet_prefix=$(dirname "$(facet runtime-path)")
PATH="$facet_prefix/libexec/ruby/bin:$PATH" make -j2
make wasm-rt WASI_SDK="$facet_prefix/libexec/wasi-sdk"
PATH="$facet_prefix/libexec/ruby/bin:$PATH" make install PREFIX="$HOME/.local"
export PATH="$HOME/.local/bin:$PATH"
```

This puts both `spinel` and `spin` on your `PATH`.

The Linux CLI includes a static SQLite 3.54.1 archive. Native builds that use SQLite link it into the executable. See [local checkout development](../internals/development.md) for the source-build override.

## Create an app

The starter uses SQLite by default. Press Enter when `facet new` asks which database to use. If you choose PostgreSQL, complete the generated `DATABASE.md` setup before running `facet dev`.

Create and run the starter app:

```sh
facet new my-app
cd my-app
facet dev
```

The name is optional: `facet new` prompts for it. Follow the generated `README.md` for app setup. After cloning a starter app, run `facet start` from its root to link the installed runtime and enable its Git hooks. The separate [posts app](../../examples/posts/README.md) is an optional complete example.

The generated `AGENTS.md` lists app conventions and guides by task. After
`facet new` or `facet start`, open `.facet/runtime/guide/README.md` to browse
the guides for the linked runtime offline.

## Work in an app

The app declares the Facet runtime in `spin.toml` and commits its resolved dependencies in `spin.lock`. For a local package dependency, `facet runtime-path` prints the runtime directory supplied by the CLI. Run the following from the app directory:

```sh
spin lock          # after changing the manifest
facet build        # compile the release
facet migrate      # apply pending database migrations
facet test         # run the app tests
```

`facet build` produces the native server and browser assets in the app's ignored `build/` directory. See [Testing and deployment](testing-and-deploy.md) for running the compiled release in production.
