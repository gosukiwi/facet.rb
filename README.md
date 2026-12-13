# Facet.rb

Facet.rb is a web framework for Ruby compiled ahead of time with Spinel. Your app compiles to a native HTTP server binary, pages render HTML on the server, and interactive components compile to WebAssembly to run Ruby in the browser.

Read the documentation at [gosukiwi.github.io/facet.rb](https://gosukiwi.github.io/facet.rb/).

## Quick start

The CLI supports Apple Silicon macOS and Linux (x86_64 and ARM64/aarch64, glibc 2.39+). Before creating an app, install Git, a native C toolchain, and [Spinel 2026.11.29](https://github.com/matz/spinel/releases/tag/2026.11.29). Build Spinel's WASI runtime only for browser components. Put `spinel` and `spin` on your `PATH`. Compilation also requires a UTF-8 locale. The installer puts `facet` in `~/.local/bin`. See [Getting started](docs/guide/getting-started.md) for platform and setup details.

```sh
curl -fsSL https://raw.githubusercontent.com/gosukiwi/facet.rb/main/install.sh | bash
export PATH="$HOME/.local/bin:$PATH"
facet new my-app
cd my-app
facet dev
```

When `facet new` asks which database to use, press Enter to select SQLite, the default.

## Example

Server views (`app/page.rbx`) render HTML on the server and pass initial props to browser components:

```ruby
require_relative "../components/counter.client.rbx"

module HomePage
  def self.render(_request)
    <html>
      <body>
        <h1>Hello from Facet.rb</h1>
        <Counter value={0} />
      </body>
    </html>
  end
end
```

Client components (`components/counter.client.rbx`) compile to WebAssembly, hold per-instance Ruby state in the browser, patch the DOM on updates, and can call browser APIs with `js.call`:

```ruby
class Counter
  def initialize(start = 0)
    @count = start
  end

  def increment
    @count += 1
  end

  def copy
    js.call("navigator.clipboard.writeText", @count.to_s)
  end

  def render
    <div>
      <button on_click={:increment}>Count: {@count}</button>
      <button on_click={:copy}>Copy</button>
    </div>
  end
end
```

## Documentation

- [Documentation site](https://gosukiwi.github.io/facet.rb/): Rendered guides and reference.
- [Consumer guide](docs/guide/README.md): Building apps with Facet.rb.
- [Framework internals](docs/internals/README.md): Contributing to Facet.rb.
- [Posts app](examples/posts/README.md): Separate, optional complete example application.
- [Framework glossary](GLOSSARY.md): Terminology used across Facet.rb.
