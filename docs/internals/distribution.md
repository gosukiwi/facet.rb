# Package and release the Facet CLI

## Review public CLI entry points

For every CLI release, review the homepage, repository `README.md`, and
[Getting started](../guide/getting-started.md) together. Keep the unpinned
installer command, supported platforms, `~/.local/bin` PATH guidance, native C
toolchain, Git, and pinned Spinel requirements, and starter commands consistent.
Getting started should show the current version-pinned installer. State that
SQLite is the starter default and link the posts app only as an optional,
separate example. Check these entry points before publishing a release.

The archive preserves the `framework/guide` symlink to `../docs/guide` so
starter apps can read the same guides through `.facet/runtime/guide` in a
checkout or an installed release. Keep the guides’ relative links to the
glossary, contributor docs, and posts deployment files intact when packaging.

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

## Linux (x86_64 and aarch64)

Run the same packager in a Linux container from macOS or Linux. Use a running
Podman machine on macOS and the same `FACET_NOTICES` directory as above.

```sh
FACET_NOTICES=/absolute/path/to/upstream-notices bin/package-facet-linux
FACET_NOTICES=/absolute/path/to/upstream-notices FACET_LINUX_PLATFORM=linux/arm64 bin/package-facet-linux
```

This writes `build/facet-0.1.0-x86_64-linux.tar.gz` and
`build/facet-0.1.0-aarch64-linux.tar.gz`. The Linux archives target
glibc 2.39 or newer, as used by Ubuntu 24.04. When building `linux/amd64` on
Apple Silicon, the Podman machine needs x86_64 emulation enabled. A native Linux
machine of the matching architecture can run the same recipe.

The Linux recipe downloads SQLite 3.54.1, checks its SHA-256, and builds a
position-independent static archive with serialized threading support and
column metadata. It disables loading SQLite extensions. The CLI stores the
archive at `libexec/sqlite/libsqlite3.a`. Native servers and operation tests
that use SQLite link the archive into their executable.

## Assemble a release

With the macOS build inputs configured as above and Podman running, run
`bin/publish 0.1.0` from an Apple Silicon Mac. Use the version in
`framework/spin.toml`. The script builds the `arm64-darwin`, `x86_64-linux`,
and `aarch64-linux` archives and their SHA-256 files into `build/release-v0.1.0/`.

From a clean checkout of the latest `main` and with the GitHub CLI signed in,
`bin/publish 0.1.0 --draft` builds and attaches all three sets of files to a GitHub
draft release for that commit. Publish the draft after testing the archives.
Once the repository is public, the installer can download the release assets
without GitHub credentials.

## Reusable builder image (GHCR)

[packaging/builder.Dockerfile](../../packaging/builder.Dockerfile) builds a
standalone Linux builder image containing Ubuntu 24.04 build dependencies,
Node.js, Portable Ruby 4.0.7, WASI SDK 34.0, precompiled Spinel 2026.11.29
(native and `wasm-rt`), and static SQLite 3.54.1 without any application or
framework checkout layers.

[.github/workflows/builder.yml](../../.github/workflows/builder.yml) builds and
smoke-tests the `linux/arm64` builder image on `ubuntu-24.04-arm` (including
compiling and serving `examples/posts`) before publishing it to
`ghcr.io/gosukiwi/facet-builder` on `builder-v*` tags or manual
`workflow_dispatch`. Package visibility is managed in GitHub Packages settings.

## Develop from a checkout

See [Development and testing](development.md) for setting up a framework checkout, `SPINEL_DIR`, `WASI_SDK`, and `FACET_SQLITE_LIBDIR`.
