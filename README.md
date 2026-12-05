# Facet.rb

Facet.rb is a prototype web framework for Ruby. Spinel compiles a Facet app into a native HTTP server. Pages arrive as HTML, and interactive components run Ruby in the browser through WebAssembly.

See the [framework glossary](GLOSSARY.md) for terminology. The [posts example](examples/posts/README.md) is a consumer app you can run and explore.

## Install the CLI

The Facet CLI archive targets Apple Silicon macOS. Install Apple's Command
Line Tools and [Spinel 2026.11.29](https://github.com/matz/spinel/releases/tag/2026.11.29)
with its WASI runtime. Put both `spinel` and `spin` on `PATH`. The Facet CLI
archive supplies its own Ruby, database gems, browser libraries, and cross
compiler. See [packaging the CLI](docs/distribution.md) for how to create
the archive from source.

```sh
mkdir -p "$HOME/.local/opt"
tar -xzf facet-0.1.0-arm64-darwin.tar.gz -C "$HOME/.local/opt"
export PATH="$HOME/.local/opt/facet-0.1.0-arm64-darwin/bin:$PATH"
facet --help
```

## Work in an app

The app declares the Facet runtime in `spin.toml` and commits its resolved dependencies in `spin.lock`. For a local package dependency, `facet runtime-path` prints the runtime directory supplied by the CLI. Run the following from the app directory:

```sh
spin lock          # after changing the manifest
facet migrate      # apply pending SQL migrations
facet dev          # serve on 127.0.0.1:3000 and rebuild on edits
```

For a release build, run `facet build` and start `./build/server`. The generated executable, views, and browser assets live in the app's ignored `build/` directory.

## Routing and rendering

The file router discovers `page.rbx`, `layout.rbx`, and `route.rb` inside `app/`. Use a directory such as `[id]` for a dynamic URL segment. Views import components with literal `require_relative` paths including the `.rbx` extension. RBX escapes interpolated text and attribute values.

A page supplies GET, and a sibling route handler can supply POST at the same URL. Plain Ruby handlers can also supply GET. Each HTTP method has one handler per route. For example, `app/health/route.rb` can return a text response:

```ruby
require "facet"

module HealthRoute
  def self.get(_operations, _params)
    Response.text("ok")
  end
end
```

Facet passes the app's operations object and route parameters to handlers. POST handlers also receive URL-encoded form data. An optional final `Request` argument exposes cookies and content negotiation. Handlers can return HTML, text, JSON, or a redirect.

Server views render from their arguments. A client component ends its instance `render` method with one root tag. Facet renders it on the server, marks the root, and mounts the component in the browser with its initial props. Browser events call the component's Ruby methods and the bridge applies changed markup.

## Migrations

Applications keep numbered SQL files in `migrations/`. The CLI applies them in numeric order, recording each successful version in the same transaction. After a failure, fix the file and rerun `facet migrate`. A same-named file under `migrations/postgresql/` supplies PostgreSQL-specific SQL.

Select a database with `facet migrate [database]` or `FACET_DATABASE`. The default is `build/app.sqlite3`. Applications own their connection setup in `application.rb`.

## Framework development

From a framework checkout with Node.js 20+ and CRuby 3.4+, run
`bundle install` and `bundle exec bin/test`.
The suite uses temporary app fixtures to exercise RBX compilation, route
generation, HTTP request handling, client instance state, and migrations. It runs without building Spinel,
installing the WASI SDK, or starting the example app.
With `SPINEL_DIR` and `WASI_SDK` set and `npm ci` complete, the suite
also checks WASM reuse and invalidation with the pinned toolchain.

The [internal framework notes](docs/framework.md) cover the compiler, router, and browser bridge. The [distribution guide](docs/distribution.md) covers developing from a checkout and packaging the CLI.
