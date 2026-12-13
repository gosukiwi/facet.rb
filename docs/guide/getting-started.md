# Getting started

## Install the CLI and Spinel

Facet CLI 0.1.0 supports Apple Silicon macOS and Linux (x86_64 and ARM64/aarch64) with glibc 2.39 or newer. Install the current release with:

```sh
curl -fsSL https://raw.githubusercontent.com/gosukiwi/facet.rb/main/install.sh | bash
```

To pin this release, use `curl -fsSL https://raw.githubusercontent.com/gosukiwi/facet.rb/main/install.sh | bash -s -- 0.1.0`. The installer puts the `facet` launcher in `~/.local/bin`. Add that directory to your `PATH` if it is not already there. It verifies the release archive and installs Ruby, RuboCop, the PostgreSQL gem, browser libraries, and the cross compiler bundled with it. You can also download a release archive and extract it yourself. See [packaging the CLI](../internals/distribution.md) for source builds, or [local checkout development](../internals/development.md) if working from a framework checkout.

Before creating an app, install Git, a native C toolchain, and [Spinel 2026.11.29](https://github.com/matz/spinel/releases/tag/2026.11.29) with its WASI runtime. Put both `spinel` and `spin` on your `PATH`.

The Linux CLI includes a static SQLite 3.54.1 archive. Native builds that use SQLite link it into the executable. See [local checkout development](../internals/development.md) for the source-build override.

## Create an app

After installing the CLI and Spinel, create a starter app:

```sh
facet new my-app
cd my-app
```

The name is optional: `facet new` prompts for it. The starter uses SQLite by default. Choose PostgreSQL when prompted if preferred. Follow the generated `README.md` and `DATABASE.md` for setup. After cloning a starter app, run `facet start` from its root to link the installed runtime and enable its Git hooks. The separate [posts app](../../examples/posts/README.md) is an optional complete example.

The generated `AGENTS.md` lists app conventions and guides by task. After
`facet new` or `facet start`, open `.facet/runtime/guide/README.md` to browse
the guides for the linked runtime offline.

## Work in an app

The app declares the Facet runtime in `spin.toml` and commits its resolved dependencies in `spin.lock`. For a local package dependency, `facet runtime-path` prints the runtime directory supplied by the CLI. Run the following from the app directory:

```sh
spin lock          # after changing the manifest
facet build        # compile the release
facet migrate      # apply pending database migrations
facet dev          # serve on 127.0.0.1:3000 and rebuild on edits
facet test         # run the app tests
```

`facet build` produces the native server and browser assets in the app's ignored `build/` directory. See [Testing and deployment](testing-and-deploy.md) for running the compiled release in production.
