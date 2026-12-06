# Package and release the Facet CLI

## macOS arm64

Use Apple's Command Line Tools, Node.js with npm, and the extracted
[WASI SDK 34 for arm64 macOS](https://github.com/WebAssembly/wasi-sdk/releases/tag/wasi-sdk-34).
Use a relocatable [Homebrew Portable Ruby](https://formulae.brew.sh/formula/portable-ruby)
4.0.7 prefix. You can also use a relocatable build of the same Ruby release
with its standard libraries. Fetch the binary gems into a staging directory.

```sh
mkdir -p "$PWD/build/gem-cache"
(
  cd "$PWD/build/gem-cache"
  gem fetch nokolexbor --version 0.8.0 --platform arm64-darwin
  gem fetch pg --version 1.7.0 --platform arm64-darwin
  for gem in $(ruby --disable-gems ../../packaging/locked-quality-gems ../../Gemfile.lock); do
    curl -fsSL "https://rubygems.org/downloads/$gem.gem" -o "$gem.gem"
  done
)
```

Prepare a directory containing the third-party notices listed below. Use the
licenses for the exact inputs you are packaging and save them under the
filenames below.

| Input | Include |
| --- | --- |
| [Ruby 4.0.7 source archive](https://cache.ruby-lang.org/pub/ruby/4.0/ruby-4.0.7.tar.gz) | `ruby-4.0.7/BSDL`, `COPYING`, `COPYING.ja`, and `LEGAL` |
| Homebrew Portable Ruby's static dependencies | [openssl-4.0.2-LICENSE.txt](https://raw.githubusercontent.com/openssl/openssl/openssl-4.0.2/LICENSE.txt) and [libyaml-0.2.5-License](https://raw.githubusercontent.com/yaml/libyaml/0.2.5/License) |
| pg binary gem's static and shared dependencies | [openssl-3.6.5-LICENSE.txt](https://raw.githubusercontent.com/openssl/openssl/openssl-3.6.5/LICENSE.txt) and [postgresql-18.6-COPYRIGHT](https://raw.githubusercontent.com/postgres/postgres/REL_18_6/COPYRIGHT) |
| Lexbor in the Nokolexbor binary gem | [lexbor-LICENSE](https://github.com/lexbor/lexbor/blob/b2c0a617f3f3ccbef9b51aa8910711b75c45f903/LICENSE) and [lexbor-NOTICE](https://github.com/lexbor/lexbor/blob/b2c0a617f3f3ccbef9b51aa8910711b75c45f903/NOTICE) |
| WASI SDK | [wasi-sdk-LICENSE.txt](https://raw.githubusercontent.com/WebAssembly/wasi-sdk/wasi-sdk-34/LICENSE), [llvm-LICENSE.txt](https://raw.githubusercontent.com/llvm/llvm-project/895aa2c896ad/llvm/LICENSE.TXT), and [wasi-libc-2e6fb9d8ee0c notices](https://github.com/WebAssembly/wasi-libc/tree/2e6fb9d8ee0c) |

Under `wasi-libc-2e6fb9d8ee0c/` include the top-level `LICENSE*` files, musl's `COPYRIGHT`,
cloudlibc's `LICENSE`, and the musl-fts `COPYING` and `NOTICE.wasi-libc.md`.
The recipe copies the gem and npm licenses directly from those packages.

```sh
FACET_RUBY_PREFIX=/absolute/path/to/portable-ruby-4.0.7 \
FACET_WASI_SDK=/absolute/path/to/wasi-sdk-34.0 \
FACET_GEM_CACHE="$PWD/build/gem-cache" \
FACET_NOTICES=/absolute/path/to/upstream-notices \
FACET_NODE="$(command -v node)" \
FACET_NPM=/absolute/path/to/npm-cli.js \
bin/package-facet
```

The recipe verifies the binary gems and RuboCop dependency archives against
`Gemfile.lock`, installs them
into an isolated directory, and uses
`npm ci` with the committed lockfile in a staging directory. It writes
`build/facet-0.1.0-arm64-darwin.tar.gz`. The archive can be unpacked to a new
location. If an app declares the runtime by an absolute path, update its
`spin.toml` and run `spin lock` after moving that runtime.

## Linux x86_64

Run the same packager in a Linux container from macOS or Linux. Use a running
Podman machine on macOS and the same `FACET_NOTICES` directory as above.

```sh
FACET_NOTICES=/absolute/path/to/upstream-notices bin/package-facet-linux
```

This writes `build/facet-0.1.0-x86_64-linux.tar.gz`. The Linux archive targets
glibc 2.39 or newer, as used by Ubuntu 24.04. When building on Apple Silicon,
the Podman machine needs x86_64 emulation enabled. A native Linux x86_64 machine
can run the same recipe.

The Linux recipe downloads SQLite 3.54.1, checks its SHA-256, and builds a
position-independent static archive with serialized threading support and
column metadata. It disables loading SQLite extensions. The CLI stores the
archive at `libexec/sqlite/libsqlite3.a`. Native servers and operation tests
that use SQLite link the archive into their executable.

## Assemble a release

With the macOS build inputs configured as above and Podman running, run
`bin/publish 0.1.0` from an Apple Silicon Mac. Use the version in
`framework/spin.toml`. The script builds both archives and their SHA-256
files into `build/release-v0.1.0/`.

From a clean checkout of the latest `main` and with the GitHub CLI signed in,
`bin/publish 0.1.0 --draft` builds and attaches both sets of files to a GitHub
draft release for that commit. Publish the draft after testing the archives.
Once the repository is public, the installer can download the release assets
without GitHub credentials.

## Develop from a checkout

Install CRuby 3.4+, the development gems, and the browser assets.

```sh
bundle install
npm ci
export PATH="$PWD/bin:$PATH"
```

Use the pinned installed Spinel with `spin` and `spinel` on `PATH`, or set
`SPINEL_DIR` to the root of a built Spinel checkout. To use a checkout, run
`make deps`, `make`, and `make wasm-rt` there. Export `WASI_SDK` with the
absolute path to the SDK. Run the same commands from the app directory with
`bundle exec facet`, for example `bundle exec facet build` followed by
`bundle exec facet migrate`.
The posts example in the checkout already declares the local runtime.

On Linux x86_64, a source checkout can build the same archive with a C
compiler, `ar`, `curl`, `sha256sum`, and `unzip`.

```sh
packaging/build-sqlite "$PWD/build/sqlite"
export FACET_SQLITE_LIBDIR="$PWD/build/sqlite"
```

`FACET_SQLITE_LIBDIR` takes precedence over the packaged archive. Point it at a
directory containing a target-compatible `libsqlite3.a`. Facet gives the
native linker a temporary search directory containing only that archive.
Without an override or packaged archive, Spinel uses its normal SQLite
library resolution, including on macOS.
