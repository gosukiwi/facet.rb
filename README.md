# Facet.rb framework prototype

The framework lives in `framework/`. [The posts example](examples/posts) is
the application a framework user would write. Spinel compiles its server to a
native executable and its browser components to WebAssembly. See the
[internal framework notes](docs/framework.md) for build and runtime details.

## A consumer app

```text
examples/posts/
  spin.toml                        # Declare the app's Spinel dependencies
  application.rb                    # Read app configuration and wire operations
  app/
    layout.rbx                      # Shared page layout
    page.rbx                        # GET /
    posts/
      page.rbx                      # GET /posts
      route.rb                      # POST /posts
      [id]/route.rb                # GET and POST /posts/:id
      mine/route.rb                # GET /posts/mine
    api/posts/route.rb              # GET and POST /api/posts
  components/
    counted_field.client.rbx         # Text field, state, and browser label
    post_form.client.rbx            # Form submission and inline validation
    post_link.rbx
  infrastructure/database.rb       # Open the SQLite connection
  migrations/001_create_posts.sql   # Create the posts table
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
- A plain Ruby `route.rb` can `require "facet"` and define
  `self.get(operations, params, request)` or
  `self.post(operations, params, form, request)` in a named module. The final
  `Request` argument is optional. It exposes methods such as
  `request.accepts_json?` and `request.cookie("session")`. Return a
  `Response` using `Response.html`, `Response.text`, `Response.json` or
  `Response.redirect`. `params` contains the dynamic path segments. POST requests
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

## Install Facet and run the example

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

Copy `examples/posts/` to an app directory of your choice, excluding generated
`build/` output. In the copied app's `spin.toml`, set `dependencies.facet.path`
to the absolute path printed by `facet runtime-path`. Keep the `pg`
dependency and run these commands from the copied app's directory.

```sh
spin lock
facet migrate
facet build
./build/server
```

Open [the posts page](http://127.0.0.1:3000/posts). Create an author account
from the navigation, then open **Your posts**. Type in the title and body fields
to see the independent Ruby counters. Submit to create a private draft.
The local server takes an optional port and database, in that order.

### App configuration

The app owns its `spin.toml`, `spin.lock`, migrations, and `application.rb`.
The manifest declares native dependencies. The app's `Application.operations`
method reads its configuration and wires repositories and operations.
For the posts app, both the local executable and `facet migrate` choose
the database from an explicit argument, then `FACET_DATABASE`, then
`build/app.sqlite3`. `facet dev` inherits `FACET_DATABASE` and shares the
local default. Use a `postgresql://` or `postgres://` URL for PostgreSQL.
Production requires `FACET_DATABASE` and the HTTP settings in the release
example below.

### Database migrations

Run `facet migrate [database]` in the app directory before building or starting
the app. The command applies
the app's `migrations/NUMBER_name.sql` files in numeric order to a SQLite
database. Each file has a unique version number. The runner records a
successful file's version in `facet_schema_migrations` in the same transaction
as its SQL. Running the command again skips recorded versions. If a file fails,
the runner rolls back that file and stops. Fix that file and rerun the command
to continue. Add a new numbered file for each subsequent schema change.
The runner manages transactions for migration SQL.

For PostgreSQL, a file with the same name under `migrations/postgresql/` takes
precedence over the SQLite migration. To keep data outside `build/`, set
`FACET_DATABASE` or pass the same path to the migration command and server.

```sh
facet migrate /path/to/posts.sqlite3
./build/server 3000 /path/to/posts.sqlite3
```

Start the publishing example with a fresh database. Posts from earlier
prototypes lack author IDs. Keep the previous database and select a new path
if the migration reports existing posts.

### Build output

`facet build` builds the app in the current directory.
Each app's `build/` contains generated Ruby and C, compiled executables and
Wasm, and copies of browser runtime assets. The HTTP adapter binds to
`127.0.0.1` and handles one connection at a time. Spinel emits warnings from
the bundled SQLite package for dynamic method definitions and extension
loading, outside the SQLite features used by the example.

## Framework tests

From a framework checkout with Node.js 20+ and CRuby 3.4+, run
`bundle install` and `bundle exec bin/test`.
The suite uses temporary app fixtures to exercise RBX compilation, route
generation, HTTP request handling, client instance state, and migrations. It runs without building Spinel,
installing the WASI SDK, or starting the example app.
With `SPINEL_DIR` and `WASI_SDK` set and `npm ci` complete, the suite
also checks WASM reuse and invalidation with the pinned toolchain.

## Development server

From the app directory, run `facet migrate` followed by `facet dev` and open
`http://127.0.0.1:3000/posts`. Saving Ruby, RBX, JavaScript, or C source
rebuilds the app and refreshes the page. Compilation errors appear in the
terminal while the previous build continues serving. Refreshing resets browser
component state. The example uses the same database across rebuilds.
Run `facet dev 4000` to select a different port.

In development, `Application.operations(build, args)` receives the app’s
stable `build/` directory so databases and other local data survive rebuilds.
Use `Facet::BUILD_DIR` to read generated assets for the running server.
In a regular build, both paths refer to the generated build directory.

### Author accounts in the posts example

After applying the migrations and starting the example, open `/account` and
choose **Create account**. Enter an email and a password of at least eight
characters. The app signs you in and returns to your account page. **Sign out**
revokes that browser session. Use **Sign in** to return with the same email
and password.

Passwords use a unique random salt and PBKDF2-HMAC-SHA256 with 600,000
iterations. The browser receives a 256-bit random token in a host-only,
HttpOnly, SameSite=Lax cookie scoped to the app. The database stores its
SHA-256 digest and a 14-day expiry. The example serves plain HTTP on loopback.

### Drafts and published posts

Create a draft from **Your posts**. Open the draft to edit, publish, or delete
it. Once published, readers can open the same URL and find it through the
public listing and title search. Editing updates that URL. Deleting removes
the post.

`GET /api/posts` and `GET /api/search?q=...` return published posts.
`GET /api/posts/:id` also returns a draft to its author. Sign in to create
a draft with `POST /api/posts`. To modify a post, send `action=edit`,
`action=publish`, or `action=delete` to `POST /api/posts/:id`. Creation
and editing accept the URL-encoded fields `title` and `body`. Mutations
use the author's session cookie and the app's same-origin POST check.

The source example's seed and test scripts are for development and use the
checkout's Gemfile. Run `bundle install` from the framework checkout, put
`facet` on `PATH`, and run the commands below from `examples/posts`.
To try the workflow with sample content, create a disposable database.

```sh
demo=$(mktemp -d)
bundle exec bin/seed-demo "$demo/posts.sqlite3"
./build/server 3000 "$demo/posts.sqlite3"
```

The seed command creates one published post and one private draft. It prints
the demo author's email and a randomly generated password for local sign-in.
The target path must be new.

Run the example checks after building the native server:

```sh
bundle exec ruby -Itest -e 'Dir["test/*_test.rb"].sort.each { |file| require_relative file }'
```

The HTTP test starts the compiled server against a fresh temporary database
and drives the account and post forms without JavaScript.

### Run the release locally

The posts executable supports SQLite and PostgreSQL. The native PostgreSQL
driver is the published Spinel `pg` package declared in
[`examples/posts/spin.toml`](examples/posts/spin.toml) and pinned in
[`examples/posts/spin.lock`](examples/posts/spin.lock).
Run these commands from the posts app directory.

```sh
export FACET_ENV=production FACET_BIND=127.0.0.1 FACET_PORT=3000
export FACET_ORIGIN=http://127.0.0.1:3000
export FACET_DATABASE="$PWD/posts.sqlite3"
facet migrate
facet build
./build/server
```

Open `http://127.0.0.1:3000/health` for a liveness check. The release logs the
status of each response and omits request targets, headers and bodies. Restart
with the same database to keep author sessions and posts.

For PostgreSQL, start a local disposable Podman container before the migration
step. This example binds its database port only on loopback and uses a
throwaway password.

```sh
podman run -d --name facet-posts-pg -p 127.0.0.1:5433:5432 \
  -e POSTGRES_PASSWORD=localtest -e POSTGRES_DB=facet_posts postgres:17
until podman exec facet-posts-pg pg_isready -U postgres; do sleep 1; done
export FACET_DATABASE=postgresql://postgres:localtest@127.0.0.1:5433/facet_posts
facet migrate
./build/server
```

For a TLS-terminating reverse proxy, set `FACET_ORIGIN` to its exact public
HTTPS origin, including a nondefault port, and keep `FACET_BIND` on the
private application interface. Forward the browser's Host and Origin to the
HTTP backend. An HTTPS public origin enables Secure on cookies. Forwarded
headers cannot select the public origin. The bundled database driver uses
plain TCP and targets a trusted local PostgreSQL connection.

Run the same HTTP workflow against each backend. The PostgreSQL tests use the
pg gem in the test process. They create and remove a separate database per
test and need a role with CREATEDB.

```sh
bundle exec ruby test/posts_http_test.rb
FACET_TEST_PG_URL=postgresql://postgres:localtest@127.0.0.1:5433/postgres \
  bundle exec ruby test/posts_http_test.rb
FACET_TEST_PG_URL=postgresql://postgres:localtest@127.0.0.1:5433/postgres \
  bundle exec ruby test/postgres_migrations_test.rb
```

When finished with the disposable test container, run `podman rm -f facet-posts-pg`.

Title search ignores case for ASCII letters A–Z. Accented and other Unicode
characters match literally on both databases, so `Éclair` matches `ÉCLAIR`
and `éclair` remains a distinct spelling.
