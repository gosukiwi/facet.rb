# Getting started

Build a notes app with SQLite. You'll need the Facet command line tool and
Spinel, the compiler that turns your Ruby code into a native server.
Already have both tools? [Create an app](#create-an-app).

## Install the CLI and Spinel

### Check your system

| Platform | Requirements |
| --- | --- |
| macOS | Apple Silicon, Git, Command Line Tools and OpenSSL 3 |
| Linux | x86_64 or ARM64 (aarch64), glibc 2.39 or newer, Git and a C toolchain |

On Debian or Ubuntu, install the build tools and libraries.

```sh
sudo apt install build-essential git pkg-config libsqlite3-dev libssl-dev xz-utils curl
```

Compilation needs a UTF-8 locale. If `locale charmap` doesn't print `UTF-8`,
run `export LC_ALL=C.UTF-8` on Ubuntu or `export LC_ALL=en_US.UTF-8` on macOS.

### Install Facet

The installer verifies the release archive and installs the CLI with its own
Ruby, RuboCop, PostgreSQL driver, browser libraries and cross compiler.

```sh
curl -fsSL https://raw.githubusercontent.com/gosukiwi/facet.rb/main/install.sh | bash
export PATH="$HOME/.local/bin:$PATH"
facet runtime-path
```

Save the `export` line in your shell profile so new terminals can find
`facet`, `spin` and `spinel`.

To install a specific version, pass it to the installer. For example, replace
`bash` with `bash -s -- 0.1.0` in the first command. You can also
[unpack a release yourself](../internals/distribution.md) or
[work from a source checkout](../internals/development.md).

### Build and install Spinel

Download the [Spinel 2026.11.29 release archive](https://github.com/matz/spinel/releases/download/2026.11.29/spinel-2026.11.29.tar.xz).
Use this archive because the source snapshots GitHub generates omit
`.spinel-dist`, which identifies the compiler revision.

Extract it outside any Git checkout. In the extracted directory, run the
following commands with the Ruby that ships with Facet.

```sh
facet_prefix=$(dirname "$(facet runtime-path)")
PATH="$facet_prefix/libexec/ruby/bin:$PATH" make -j2
PATH="$facet_prefix/libexec/ruby/bin:$PATH" make install PREFIX="$HOME/.local"
spinel --version
```

The output should start with `spinel 2026.11.29`.
See [Spinel's build instructions](https://github.com/matz/spinel/blob/2026.11.29/README.md#building)
for help with the build.

## Create an app

Choose a directory for your project. Run `facet new` and press Enter at
the database prompt to use SQLite. If you choose PostgreSQL, follow the
generated `DATABASE.md` before starting the server.

```sh
facet new my-app
cd my-app
facet dev
```

Open [the welcome page](http://127.0.0.1:3000/). Edit the heading in
`app/page.rbx` and save the file. Facet rebuilds the app and reloads the page.

### Save your first note

The welcome page works without any tables. To create the notes table,
stop the server with Ctrl+C and run these commands in `my-app`.

```sh
facet build
facet migrate
facet dev
```

Open [Notes](http://127.0.0.1:3000/notes), create a note and reload the
page. The SQLite starter saves your notes in `development.sqlite3`.

## Add browser components

Skip this step for server-only apps. For `.client.rbx` files, build Spinel's WebAssembly runtime with
the SDK that ships with Facet. Return to the extracted Spinel directory.

```sh
facet_prefix=$(dirname "$(facet runtime-path)")
make wasm-rt WASI_SDK="$facet_prefix/libexec/wasi-sdk"
PATH="$facet_prefix/libexec/ruby/bin:$PATH" make install PREFIX="$HOME/.local"
```

Back in the app, follow [Client components](views-and-browser.md#client-components)
to handle browser events in Ruby.

## Work in an app

Follow a note submission in [App architecture](app-architecture.md) to see where the starter app validates and saves each note.

- After cloning an existing starter app, run `facet start` in its root to link the runtime and enable Git hooks.
- After changing dependencies in `spin.toml`, run `spin lock` and commit `spin.lock`.
- Run `facet test` to check your changes. See [Testing and deployment](testing-and-deploy.md) for production builds.
- Open `.facet/runtime/guide/README.md` for offline guides. The generated `AGENTS.md` lists app conventions.
