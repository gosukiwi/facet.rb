# Facet.rb

Facet.rb is a prototype web framework for Ruby. Spinel compiles a Facet app into a native HTTP server. Pages arrive as HTML, and interactive components run Ruby in the browser through WebAssembly.

## Quick start

Install the Facet CLI and [Spinel 2026.11.29](https://github.com/matz/spinel/releases/tag/2026.11.29) (with `spinel` and `spin` on your `PATH`), then create and run an app:

```sh
curl -fsSL https://raw.githubusercontent.com/gosukiwi/facet.rb/main/install.sh | bash
facet new my-app
cd my-app
facet dev
```

See [Getting started](docs/guide/getting-started.md) for platform requirements, specific release versions, and Spinel/database setup.

## Documentation

- **Using Facet.rb (App Developers)**: [Consumer Guide](docs/guide/README.md)
- **Building Facet.rb (Contributors)**: [Framework Internals](docs/internals/README.md)
- **Example App**: [Posts Example](examples/posts/README.md)
- **Terminology**: [Framework Glossary](GLOSSARY.md)
