# Facet.rb

Facet.rb is a web framework for Ruby compiled ahead of time with Spinel. Your app compiles to a native HTTP server binary, pages render HTML on the server, and interactive components compile to WebAssembly to run Ruby in the browser.

Read the documentation at [gosukiwi.github.io/facet.rb](https://gosukiwi.github.io/facet.rb/).

## Quick start

Install the Facet CLI and [Spinel 2026.11.29](https://github.com/matz/spinel/releases/tag/2026.11.29) (with `spinel` and `spin` on your `PATH`), then create and run an app:

```sh
curl -fsSL https://raw.githubusercontent.com/gosukiwi/facet.rb/main/install.sh | bash
facet new my-app
cd my-app
facet dev
```

See [Getting started](docs/guide/getting-started.md) for platform requirements, release versions, and Spinel or database setup.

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
- [Posts example](examples/posts/README.md): Complete example application.
- [Framework glossary](GLOSSARY.md): Terminology used across Facet.rb.
