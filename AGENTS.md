# Working on Facet.rb

Facet.rb is a greenfield project. Breaking changes are welcome. Remove obsolete APIs and compatibility shims when replacing a design, and update the examples, tests, and documentation in the same change.

Read [the framework architecture](docs/internals/architecture.md) before changing RBX, routing, or the browser bridge. See [development and testing](docs/internals/development.md) for checkout setup, `bin/test`, and linting.

- Put framework code in `framework/` and keep the posts app in `examples/posts/` as a consumer example. Use small fixtures in `test/` to test framework behavior.
- Run `bin/test` for framework changes. For compiler or browser changes, also build the example with the pinned Spinel toolchain and use the Safari MCP to check browser behavior.
- Treat each app's `build/` directory as generated. Edit the Ruby, RBX, C, or JavaScript source that produces the output.
- Use render arguments and locals in server views. Keep persistence behind operations and repositories. Client components keep per-instance state in Ruby.
- Keep documentation organized by audience: consumer docs in `docs/guide/`, contributor/internals docs in `docs/internals/`, and a minimal `README.md`. When changing a CLI command, env var, public API, or internal invariant, update the corresponding doc (and `GLOSSARY.md` if terms change) in the same change.
