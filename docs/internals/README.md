# Facet.rb Internals

Documentation for contributors, maintainers, and anyone working on the Facet.rb framework itself.

## Contents

- [Development and testing](development.md): Checkout setup, `bin/test`, Spinel/WASI overrides, linting, hooks, and browser verification.
- [Architecture](architecture.md): Build pipeline, RBX lowering, route compiler, HTTP supervisor/worker model, browser Wasm bridge, and dev build cache.
- [Packaging and releasing](distribution.md): Building release archives for macOS arm64 and Linux (x86_64 and aarch64), static SQLite builds, `bin/publish`, and the GHCR builder image.
- [Distribution notices](distribution-notices.md): Third-party license notices for packaged releases.

## Repository layout

- `framework/`: Framework runtime, CLI, build pipeline, RBX compiler, and browser bridge/host C adapter.
- `test/`: Framework test suite and small fixtures (including `test/browser/` and `test/build/`).
- `examples/posts/`: Consumer example application used for integration and browser verification.
- `packaging/`: Scripts, Containerfile, and builder Dockerfile for release archives, static SQLite, and the GHCR builder image.
- `bin/`: `facet`, `test`, `package-facet`, `package-facet-linux`, and `publish`.

See [AGENTS.md](../../AGENTS.md) for contributor conventions and [the consumer guide](../guide/README.md) for app-facing documentation.
