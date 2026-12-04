# Facet.rb framework prototype

The framework lives in `framework/`. [The posts example](examples/posts) is
the application a framework user would write. Spinel compiles its server to a
native executable and its browser components to WebAssembly. See the
[internal framework notes](docs/framework.md) for build and runtime details.

## A consumer app

```text
examples/posts/
  application.rb                    # Wire database, repositories, and operations
  app/
    layout.rbx                      # Shared page layout
    page.rbx                        # GET /
    posts/
      page.rbx                      # GET /posts
      route.rb                      # POST /posts
      [id]/page.rbx                 # GET /posts/:id
    api/posts/route.rb              # GET and POST /api/posts
  components/
    counted_field.client.rbx         # Text field, state, and browser label
    post_form.client.rbx            # Form submission and inline validation
    post_link.rbx
  infrastructure/database.rb       # Open the SQLite connection
  models/post.shared.rb             # Plain Ruby data for server and browser use
  operations/posts.rb
  repositories/posts.rb
  build/                            # Generated and gitignored
```

`app/` is the file router. Shared views, browser code, operations, and
repositories live beside it. The framework discovers `page.rbx`, `layout.rbx`,
and `route.rb` under `app/`, and builds imported `.client.rbx`
components for the browser. Each view declares dependencies with `require_relative`.
Use a literal path and include `.rbx` for view imports. The compiler resolves
relative paths from the source view and compiles imported RBX files as needed.

At startup, `application.rb` opens SQLite through `infrastructure/database.rb`
and passes the connection to the posts repository. It returns an `OpenStruct`
with a `posts` group, so pages and routes call methods such as
`operations.posts.list_posts`. The repository owns the SQL and builds plain
Ruby `Post` objects from the rows it reads.

`models/post.shared.rb` can compile for the server and browser. When a client
needs a post, send its field values as data and construct a new `Post` in the
browser. The `.shared.rb` suffix is a convention today.

- Pages and components use RBX tags, quoted attributes, and Ruby expressions
  in braces. A markup expression starts on its own line. The framework
  escapes interpolated text and attribute values and lowers the markup to Ruby.
- A sibling `route.rb` handles POST submissions. The posts handler calls
  an operation to validate input, then a repository to persist it with
  bound SQL parameters. It returns JSON to the enhanced form. A native
  submission gets a redirect on success or the form HTML on validation failure.
- A plain Ruby `route.rb` can define `self.get(operations, params)` or
  `self.post(operations, params, form)` in a named module. Both return a
  `Response`. `params` contains the dynamic path segments. POST requests
  use URL-encoded form data. `/api/posts` shows both methods with JSON
  responses. A page can supply GET at the same URL where `route.rb` supplies
  POST. The build rejects duplicate handlers for a method.

## Server and client state

Server RBX views render from their arguments and fresh server reads. Render
locals last for the request. Repositories and sessions hold state that needs
to survive requests. The posts handler persists completed submissions in SQLite
and sends draft values back in the HTML when validation fails.

`PostForm` renders `<CountedField name="title" caption="Title" />` and
passes `value:` when it has a draft. With no value, the framework constructs
the Ruby object with no arguments so the component supplies its own default.
With a value, the framework passes it to `initialize`. The remaining keyword
props go to the component's instance `render`, which ends with one root tag.
Both the input value and the initial count are in the server HTML.

The compiler adds a mount marker to the root and builds the component to
Wasm. The browser creates a Ruby object from the initial props and wires up
the declared events. `CountedField` uses `on_input={:change_text}`. After the
handler runs, Ruby renders the view and the bridge applies changes to the
page. Mounted instances of the same class share a Wasm instance per document
and keep their own Ruby state.

Application authors work in Ruby and RBX. The C file in `framework/browser/`
adapts Spinel's C interface to WebAssembly exports. The JavaScript file in
the same directory listens for browser events, passes UTF-8 bytes to Wasm,
and updates the page. Both are shared framework source.

## Build and run the example

You need CRuby 3.4+ for the build step, Node.js with npm, a C toolchain,
SQLite development headers, and [WASI SDK 34](https://github.com/WebAssembly/wasi-sdk/releases/tag/wasi-sdk-34).
Build the pinned Spinel release once:

```sh
git clone --depth 1 --branch 2026.11.29 https://github.com/matz/spinel.git /path/to/spinel
export SPINEL_DIR=/path/to/spinel
export WASI_SDK=/path/to/wasi-sdk
make -C "$SPINEL_DIR" deps
make -C "$SPINEL_DIR" -j4
make -C "$SPINEL_DIR" -j4 wasm-rt
```

From the framework checkout:

```sh
npm ci
bin/build examples/posts
examples/posts/build/server
```

Open [the posts page](http://127.0.0.1:3000/posts). Type in the title and body
fields to see the independent Ruby counters, then submit to save the post.
The server takes an optional port and SQLite path, in that order. The default
database is `examples/posts/build/prototype-posts.sqlite3`. Pass a path
outside `build/` to keep data independently of generated files.

`bin/build` accepts an application directory and defaults to the posts example.
Each app's `build/` contains generated Ruby and C, compiled executables and
Wasm, and copies of browser runtime assets. The HTTP adapter binds to
`127.0.0.1` and handles one connection at a time. Spinel emits warnings from
the bundled SQLite package for dynamic method definitions and extension
loading, outside the SQLite features used by the example.

## Framework tests

Run `bin/test` with CRuby and Minitest installed (`gem install minitest`).
The suite uses temporary app fixtures to exercise RBX compilation, route
generation, HTTP request handling, and client instance state. It runs without building Spinel,
installing the WASI SDK, or starting the example app.
With `SPINEL_DIR` and `WASI_SDK` set and npm dependencies installed, the suite
also checks WASM reuse and invalidation with the pinned toolchain.

## Development server

With the same toolchain configured, run `bin/dev examples/posts` and open
`http://127.0.0.1:3000/posts`. Saving Ruby, RBX, JavaScript, or C source
rebuilds the app and refreshes the page. Compilation errors appear in the
terminal while the previous build continues serving. Refreshing resets browser
component state. The example uses the same database across rebuilds.
An optional port and application arguments follow the app directory.

In development, `Application.operations(build, args)` receives the app’s
stable `build/` directory so databases and other local data survive rebuilds.
Use `Facet::BUILD_DIR` to read generated assets for the running server.
In a regular build, both paths refer to the generated build directory.
