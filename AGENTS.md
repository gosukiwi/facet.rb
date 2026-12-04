# Working on Facet.rb

Facet.rb is a greenfield project. Breaking changes are welcome. Remove obsolete APIs and compatibility shims when replacing a design, and update the examples and tests in the same change.

Read [the internal framework notes](docs/framework.md) before changing RBX,
routing, or the browser bridge. The [README](README.md) has setup instructions.

- Put framework code in `framework/` and keep the posts app in `examples/posts/`
  as a consumer example. Use small fixtures in `test/` to test framework behavior.
- Run `bin/test` for framework changes. For compiler or browser changes, also build
  the example with the pinned Spinel toolchain and use the Safari MCP to check
  browser behavior.
- Treat each app's `build/` directory as generated. Edit the Ruby, RBX, C, or
  JavaScript source that produces the output.
- Use render arguments and locals in server views. Keep persistence behind
  operations and repositories. Client components keep per-instance state in Ruby.
