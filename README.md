# Facet.rb

Facet.rb is a prototype web framework for Ruby. Spinel compiles a Facet app into a native HTTP server. Pages arrive as HTML, and interactive components run Ruby in the browser through WebAssembly.

See the [framework glossary](GLOSSARY.md) for terminology. The [posts example](examples/posts/README.md) is a consumer app you can run and explore.

## Install the CLI

Facet releases support Apple Silicon macOS and Linux x86_64 with glibc 2.39
or newer. Once a public release is available, install the current version with:

```sh
curl -fsSL https://raw.githubusercontent.com/gosukiwi/facet.rb/main/install.sh | bash
```

Append `-s -- 0.1.0` to `bash` to install a specific release. The installer
puts the launcher in `~/.local/bin`. It verifies the release archive and
installs Ruby, RuboCop, the PostgreSQL gem, browser libraries, and the cross compiler
bundled with it. You can also download a release archive and extract it
yourself. See [packaging the CLI](docs/distribution.md) for source builds.

To compile an app, install a native C toolchain and
[Spinel 2026.11.29](https://github.com/matz/spinel/releases/tag/2026.11.29)
with its WASI runtime. Put both `spinel` and `spin` on your PATH.
The Linux x86_64 CLI includes a static SQLite 3.54.1 archive. Native builds
that use SQLite link it into the executable. See the
[distribution guide](docs/distribution.md#develop-from-a-checkout) for the
source-build override.

## Create an app

After installing the CLI and Spinel, create a starter app:

```sh
facet new my-app
cd my-app
```

The name is optional: `facet new` prompts for it. Choose SQLite (the default)
or PostgreSQL when prompted. Follow the generated `README.md` and
`DATABASE.md` for setup. After cloning a starter app, run `facet start` from
its root to link the installed runtime and enable its Git hooks.

## Work in an app

The app declares the Facet runtime in `spin.toml` and commits its resolved dependencies in `spin.lock`. For a local package dependency, `facet runtime-path` prints the runtime directory supplied by the CLI. Run the following from the app directory:

```sh
spin lock          # after changing the manifest
facet build        # compile the release
facet migrate      # apply the release's SQLite migrations
facet dev          # serve on 127.0.0.1:3000 and rebuild on edits
facet test         # run the app tests
```

Run `facet build` to produce the native server and browser assets in the app's
ignored `build/` directory. Build for the deployment machine's OS and
architecture, then deploy the directory together. Run
`FACET_ENV=production ./build/server` with the app's production configuration
to start the supervisor and its four workers, each with two handler slots.
Install the CLI and Spinel on the build machine. For deployments below a URL prefix, see [mounted deployments](docs/framework.md#mounted-deployments). See the [posts demo](examples/posts/README.md#run-the-release-locally)
for the production settings.

## Routing and rendering

The file router discovers `page.rbx`, `layout.rbx`, and `route.rb` inside `app/`. Use a directory such as `[id]` for a dynamic URL segment. Views import components with literal `require_relative` paths including the `.rbx` extension. RBX escapes interpolated text and attribute values.

A page supplies GET, and a sibling route handler can supply POST, PUT, PATCH, or DELETE at the same URL. Plain Ruby handlers can also supply GET. Each HTTP method has one handler per route. For example, `app/health/route.rb` can return a text response:

```ruby
require "facet"

module HealthRoute
  def self.get(_request)
    Response.text("ok")
  end
end
```

Use `Facet.path` to build a URL from a known route pattern. The pattern and
`params:` hash must be literal at the call site; Facet checks during the build
that the pattern exists and the parameter names match its dynamic segments.
Segment values can be computed at runtime. Values are converted to strings and
URI-component encoded, so slashes and spaces stay inside one segment; empty,
`.` and `..` values raise `ArgumentError`. The optional `query:` hash is encoded
with form encoding (`+` for spaces):

```ruby
Facet.path("/posts/[id]", params: { id: post.id }, query: { tab: "comments" })
```

The runtime `FACET_BASE_PATH` is prefixed to generated paths. At `/my-app`,
`Facet.path("/")` returns `/my-app`, and a query follows that path directly.
Use `Facet.asset_path("global.css")` for `/assets/global.css` and
`Facet.asset_path("adapters/markdown_preview.js")` for an app adapter; these
also include the runtime base path. Supply paths relative to the assets directory.
Literal URLs in markup, responses, form responses, and browser code are used as
written. For client components needing URLs, generate them on the server and
pass them as props or in JSON responses.

In server web RBX, use a paired `Link` for a native anchor to a checked route:

```ruby
<Link to="/posts/[id]" params={{ id: post.id }} class="post_link">
  {post.title}
</Link>
```

`to`, `params`, and optional `query` follow the same rules as `Facet.path`.
Other attributes are passed to the anchor; `href` is generated by `Link` and
cannot be supplied. The browser follows the link with native navigation.

This API works in server views and route handlers. Invalid or dynamic patterns,
nonliteral `params:` hashes, and mismatched parameter names are build errors.
Facet checks compiled server RBX and non-hidden Ruby files under the app root,
including `vendor/`. It skips the root `test/`, `node_modules/`, and generated
build directories. Ruby files reached through symbolic links are not scanned.

Facet calls pages with `Page.render(request)` and route handlers with a single
`Request`. It calls each enclosing layout with `Layout.render(content, request)`.
Pass that same request when a handler renders a layout directly or when a server
component needs request data. Pages return an HTML fragment or `nil` for a 404.
Handlers return a `Response`, such as HTML, text, JSON, or a redirect.

Use `request.operations` for the app's operations object and `request.params` for
path parameters. GET also includes decoded query parameters, with path parameters
taking precedence. POST, PUT, PATCH, and DELETE expose submitted fields separately
through `request.form`. PUT and PATCH require an explicit Content-Length and
`application/x-www-form-urlencoded` Content-Type, even for an empty body. DELETE
may omit both headers for an empty body. GET and empty submissions expose an empty
`Facet::FormData`.
A nonempty body uses the same form rules. All write requests require the
configured Origin. The request also exposes cookies, content negotiation, and
sessions.

Dynamic segments can be constrained using literal regular expressions in route settings:

```ruby
module PostRoute
  SETTINGS = {constraints: {id: /[1-9][0-9]{0,17}/}}
end
```

Each expression must match the entire decoded segment. Captured parameters remain
strings. Constraints apply to pages and handlers in the directory and its descendants;
each parameter name inherits independently. Set a name to `nil` to clear its rule,
or set `constraints: nil` to clear all rules. A failed constraint tries the next
route and returns the usual 404 if none match. Keys must be unique parameter-name
symbols, and values must be literal regular expressions or `nil`. Constraints do not
support whole-expression recursion (`\g<0>` or `\g'0'`) or the `/e`, `/s`, and
`/n` encoding modifiers; request segments use UTF-8. These recursion tokens are
reserved even inside character classes or extended-mode comments. Named recursion
is supported.

Declare route-wide policies in a named route module with a literal `SETTINGS`
hash, even when that module has no handlers:

```ruby
module PrivateRoute
  SETTINGS = {cache_control: "no-store"}
end
```

Settings inherit independently from the nearest route directory, including the
directory's own `page.rbx` and handlers. Omit a key to inherit its parent value;
set it to `nil` to clear the inherited value. An explicit response header takes
precedence over a route setting, which takes precedence over framework-generated
fallback headers. A matched page returning `nil` applies its settings to the generated 404; an unmatched path has no route settings. Invalid `SETTINGS` declarations fail the build. See the
[routing notes](docs/framework.md#build-and-request-flow) for details.

Use a route module to run middleware before a matched page or handler.

```ruby
module AccountRoute
  SETTINGS = {middleware: {require_sign_in: :all}}

  def self.require_sign_in(request)
    return nil if request.session["user_id"]

    Response.redirect("/sign-in").no_store
  end
end
```

Each name refers to a public `self` method in the declaring module. Select
`:get`, `:post`, `:put`, `:patch`, `:delete`, or `:all`. Middleware receives
the same request as the route. Return `nil` to continue or a `Response` to
stop. Returning any other value raises an error. Sessions and route cache settings also apply
to an early response, and an explicit Cache-Control header wins.

Middleware runs from root to child, in declaration order within each directory. Use `skip_middleware: [:name]` to
remove an inherited name for a directory and its descendants, and optionally
redeclare it locally. Duplicate active names and unknown removals fail the build.
Sibling directories remain independent. Middleware runs only for matched routes,
after request validation, and does not run for assets or unmatched paths.

Applications can opt into durable sessions by providing a store through
the application `session:` callable. See the [session API and store contract](docs/framework.md#sessions).

Applications can also opt into an [in-memory or shared SQL cache](docs/cache.md)
for values used by their operations.

Server views render from their arguments. Server component props use Ruby
keywords as a convention, both when calling a component from Ruby and when
passing props from an RBX tag:

```rbx
<PostLink post={post} />
```

```ruby
PostLink.render(post: post)
```

A client component ends its instance `render` method with one root tag. Facet
renders it on the server, marks the root, and mounts the component in the
browser with its initial props. Keyword props from an RBX tag go to `render`;
the optional `value:` prop initializes the component instance separately.
Browser events call the component's Ruby methods and the bridge applies changed
markup.

## Browser JavaScript packages

Run these commands from the app directory to manage a browser dependency.

```sh
facet js pin markdown-it '^15.0.0' --path dist/browser/markdown-it.esm.min.mjs
facet js update markdown-it
facet js unpin markdown-it
```

Choose a published, self-contained ESM file relative to the package root.
Supply an exact npm version or a quoted range. `pin` creates or replaces the
entry. `update` resolves the recorded version or range and downloads the same
module path. Commit `config/javascript.json` with the app. It records each
requested version or range, its exact resolution, the jsDelivr URL, and the
module's SHA-384 integrity hash.

Place `<JavaScriptImportMap />` in the layout's `<head>` before loading
`Facet.asset_path("facet.js")` or any other module scripts. In a JavaScript adapter, load
the package by name with `import("markdown-it")`. The browser fetches the module
when the import runs. Builds and tests read the recorded pins. Only `pin` and
`update` contact jsDelivr from the CLI.

## Mail

Build plain-text and optional RBX HTML messages in application operations.
Use `services.mailer` for local previews or SMTP delivery. Declare
`mail: { mode: :preview }` or `mail: { mode: :smtp }` in the application.
See the [mail guide](docs/mail.md).

## Migrations

Put SQLite migrations in `migrations/` with names such as
`001_create_posts.sql`. `facet build` checks the names and embeds the SQL
in numeric order. Use a unique version number for each file, including when
numbers have different amounts of zero padding.

Run `facet migrate [database]` from the app directory to apply the migrations
in the existing build. On a deployed release, run `./build/server migrate`
with the app's database configuration before starting the server. Each
migration and its version record commit together. After repairing a failed
migration, rebuild and run the command again.

Applications open fresh connections from `FACET_DATABASE` by default. Use a
SQLite path or a PostgreSQL URL. An unset value leaves the database unconfigured;
an empty value is an error. An app can instead supply a `database:` callable
receiving `build, args`. The posts example uses the default; see its
[local setup](examples/posts/README.md#run-locally).

For either dialect, `FACET_DATABASE`, including a value loaded from
`FACET_ENV_FILE`, takes precedence over the migration command's optional database
argument. The argument is used when the variable is unset. PostgreSQL migrations
run through `facet migrate` from the source app directory. A same-named file
under `migrations/postgresql/` supplies PostgreSQL-specific SQL.

Open connections with `Facet::Postgres.open(url)` (require `facet/postgres`) or
`Facet::SQLite.open(path)` (require `facet/sqlite`). Repositories can share
`execute(sql, parameters)` and `transaction { ... }`; use
`execute(sql, parameters).first` to get the first row or `nil`. PostgreSQL SQL
uses `$1`, `$2`, and so on for parameters. The PostgreSQL adapter returns rows as
arrays of text values, with SQL NULL represented by `nil`. Its
`transaction` commits when the block completes, rolls back on failure, and
returns the block’s value.

PostgreSQL connections default to TLS `verify-full` in development and production,
verifying the server certificate and hostname. Supply a CA bundle with standard
PEM `BEGIN CERTIFICATE` entries using `sslrootcert=/path/to/ca.crt`.
The only supported `sslmode` values are `verify-full` and `disable`.
Use `?sslmode=disable` only for a trusted local server without TLS.

When running Facet from an MRI tool with `PGSERVICE` set, unset it and supply the
PostgreSQL URL in `FACET_DATABASE`.

## Background jobs

Apps can enqueue database-backed jobs from an operation and run them in a
separate process with `./build/server worker`. See the [background jobs
guide](docs/jobs.md) for schema setup, transaction usage, and operating workers.

## Reporting

Facet emits structured JSON events for HTTP requests and background jobs.
See the [reporting guide](docs/reporting.md) for request IDs, log levels,
and configuring an error reporter.

## App tests

Put named tests in `*_test.rb` files under `test/operations/`, `test/routes/`,
`test/components/`.
Run `facet test` from the app directory, or pass a path such as
`facet test test/operations/posts_test.rb` to run a single file. All suites use
`test("name") { ... }`, `assert_equal(expected, actual)`, and
`assert_includes(collection, value)`. An assertion failure names the test and
assertion and exits with a failure status.

Operation tests import the code they exercise and run as native Spinel
programs without app startup. Route tests run against the compiled app.
Each call to `browser_session` gives a client with its own cookies. Use
`session.get("/path")` or `session.post("/path", form: {"field" => "value"})`.
Both methods accept `accept: :json`. Inspect the response's integer
`status`, text `body`, or parsed `json`.
Facet sets `FACET_DATABASE` to a temporary SQLite database, runs the compiled
server's migration command, and starts the server against that database.
It removes the temporary database after the suite.

### Component tests

Mirror component paths under `test/components/`. For example,
`components/forms/search_field.rbx` maps to `test/components/forms/search_field_test.rb`.
Put render checks in `test("name")` and browser checks in `browser_test("name")`
in the same file. Facet starts the browser when a test first calls `mount`.

Use `require_component "components/post_form.client.rbx"` to import an
RBX file relative to the app directory. In a render test, call
`render(PostForm, value: {"title" => "asd", "body" => ""})` to inspect
the initial HTML. `view.html` returns the markup. `view.field("Title").value`
reads the value associated with a wrapping label, a label with `for`, or an
`aria-label`. `view.output("Title character count").text` reads the labeled output.

Use `mount(PostForm)` in a mount test.
Each call within a test adds an instance to the same browser page. A handle
scopes lookups to that instance. `form.field("Title").fill_in("Ruby")` uses
browser keyboard input. Pass `wait_for: "4 characters"` to `output.text` to wait
for that text for up to five seconds before comparing the result.

Mount tests use Safari WebDriver by default. Enable Safari's **Allow Remote
Automation** setting before running them. To use Safari Technology Preview, set
`FACET_WEBDRIVER` to its `safaridriver` executable. In CI, install matching
versions of Chrome or Chromium and ChromeDriver. Put `chromedriver` on `PATH`
and run `FACET_BROWSER=chrome facet test` for headless execution. Facet starts
and stops the driver and the browser session. To use an already running local
driver, set `FACET_WEBDRIVER_URL` to its `http://127.0.0.1:PORT` address.
Render and operation tests run without a browser or driver.

## Framework development

From a framework checkout with Node.js 20+ and CRuby 3.4+, run
`bundle install`, `npm ci`, and `bundle exec bin/test`. The CSS Modules tests
use the native Lightning CSS compiler installed by npm on Apple Silicon macOS
and x86-64 Linux.
Run `bundle exec bin/facet lint framework` from the checkout to check framework
Ruby, and `bundle exec bin/facet format framework` to correct layout. For the
posts app, run `bundle exec ../../bin/facet lint` or
`bundle exec ../../bin/facet format` from `examples/posts/`. The commands accept
paths and use the current project's RuboCop configuration. Both configurations
use stock rules and exclude generated build and vendor directories.

`facet lint` reports offenses without changing files. `facet format` writes safe
layout corrections. Add `--check` to report layout offenses without editing.

The packaged Facet CLI includes RuboCop and its dependencies. From a standalone
posts app, run `facet lint` or `facet format` without installing Ruby or Bundler.
Paths beginning with `-` must be written with a `./` prefix. RuboCop's
`.rubocop` options files are rejected; configure rules in `.rubocop.yml`.

Run `git config --local core.hooksPath .githooks` once per clone to enable the
pre-push hook. It runs `facet format --check` and `facet lint` for the framework
and posts app. It leaves files untouched and stops the push if any check fails.

The suite uses temporary app fixtures to exercise RBX compilation, route
generation, HTTP request handling, and client instance state without starting
the example app. Set `SPINEL_DIR` to enable native integration tests for
migrations, background jobs, `facet test`, and the production server. Set
`FACET_TEST_PG_URL` to a disposable PostgreSQL server. Use a role that can
create databases for the background job fixture. Set `WASI_SDK` to check WASM
reuse and invalidation with the pinned toolchain.

The [internal framework notes](docs/framework.md) cover the compiler, router, and browser bridge. The [distribution guide](docs/distribution.md) covers developing from a checkout and packaging the CLI.
