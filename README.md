# Ruby JSX framework prototype

The framework lives in `framework/`. [The posts example](examples/posts) is
the application a framework user would write. Spinel compiles its server to a
native executable and its browser components to WebAssembly.

## A consumer app

```text
examples/posts/
  application.rb                    # Wire operations and repositories
  app/
    layout.rbx                      # Shared page layout
    page.rbx                        # GET /
    posts/
      page.rbx                      # GET /posts
      action.rb                     # POST /posts
      [id]/page.rbx                 # GET /posts/:id
    api/posts/route.rb              # GET and POST /api/posts
  components/
    post_form.rbx
    post_link.rbx
  client/
    character_count.client.rb       # Ruby that runs in the browser
  operations/posts.rb
  repositories/posts.rb
  build/                            # Generated and gitignored
```

`app/` is the file router. Shared views, browser code, operations, and
repositories live beside it. The framework discovers `page.rbx`, `layout.rbx`,
`action.rb`, and `route.rb` under `app/`, reusable RBX views under `components/`,
and browser modules under `client/`.

- Pages and components use RBX tags, quoted attributes, and Ruby expressions
  in braces. A markup expression starts on its own line. The framework
  escapes interpolated text and attribute values and lowers the markup to Ruby.
- A sibling `action.rb` handles POST submissions. The posts action calls
  an operation to validate input, then a repository to persist it with
  bound SQL parameters. It sends a 303 to the new post or renders a 422.
- A plain Ruby `route.rb` can define `self.get(operations, params)` or
  `self.post(operations, params, form)` in a named module. Both return a
  `Response`. `params` contains the dynamic path segments. POST requests
  use URL-encoded form data. `/api/posts` shows both methods with JSON
  responses. At the same URL, a page supplies GET and an action supplies
  POST. The build rejects duplicate handlers for a method.
- A browser component declares `self.update(text)` in a Ruby module and
  returns a 32-bit integer. The example uses
  `data-ruby-component="character_count"` and an `<output>` whose `for`
  points to the input field. The framework script in the layout loads the
  compiled module once and calls it on input events.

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

Open [the posts page](http://127.0.0.1:3000/posts). Type in the body field
to see the Ruby counter run in your browser, then submit to save the post.
The server takes an optional port and SQLite path, in that order. The default
database is `examples/posts/build/prototype-posts.sqlite3`. Pass a path
outside `build/` to keep data independently of generated files.

`bin/build` accepts an application directory and defaults to the posts example.
Each app's `build/` contains generated Ruby and C, compiled executables and
Wasm, and copies of browser runtime assets. The HTTP adapter binds to
`127.0.0.1` and handles one connection at a time. Spinel emits warnings from
the bundled SQLite package for dynamic method definitions and extension
loading, outside the SQLite features used by the example.
