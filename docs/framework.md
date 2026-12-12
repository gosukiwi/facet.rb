# Facet.rb framework notes

## Build and request flow

`facet build` calls [Facet::Build](../framework/build.rb), which uses the
modules in [framework/build/](../framework/build/) to generate an app entry
point, compile the native executable with Spinel, and compile browser
components to Wasm. See the [README](../README.md) for the pinned toolchain
and commands.

Apps declare Facet and other Spinel dependencies in their own `spin.toml`.
Both release and dev builds resolve native dependencies with `spin flags`.
Native Ruby code can `require "facet"` to load the runtime, including
`Response`, `Request`, and `Facet::FormData`. Browser entry points load
`facet/browser` and use the resolved Ruby include paths for WASI. The build
copies browser assets and compiles the C host adapter from the app's
declared Facet runtime. When SQLite's static archive is configured or
bundled, native server and operation test builds pass its search path to
Spinel before package search paths. Browser builds use the Ruby include
paths alone.

- [The route compiler](../framework/build/routes.rb) discovers routes and layouts
  in `app/`. `page.rbx` renders GET, and `route.rb` can return a response for
  GET, POST, PUT, PATCH, or DELETE. Each page's `render(request)` and each handler
  method take one `Request`. Facet passes page HTML and the same request to each
  enclosing `render(content, request)`, from the innermost layout to the root.
  Handlers that render a layout directly pass their request as the second argument.
  Pass request data explicitly to components that need it.
- A named module in `route.rb` can declare a literal `SETTINGS` hash with or
  without handler methods. The router applies each setting independently to
  pages and handlers in that directory and its descendants, using the nearest
  declaration (including one in the route's own directory). An omitted key
  inherits; a key set to `nil` clears the inherited value. For response headers,
  an explicitly returned header wins over the route setting, which wins over a
  framework-generated fallback. A matched page returning nil applies its settings
  to the generated 404; an unmatched path has no route settings. Invalid declarations fail the build. See the
  [README routing section](../README.md#routing-and-rendering) for an example.
- Route middleware is declared with literal `middleware` and `skip_middleware`
  settings. Each directory removes inherited names first, then appends its own
  declarations. Middleware runs from root to child, in declaration order within
  each directory. The build validates all route modules, including settings-only
  directories, and emits direct calls to their public methods. A nil result
  continues dispatch. A Response stops dispatch and receives the same session
  commit and cache defaults as the route response. Other results raise a request
  error. Middleware runs on matched routes after request validation. It does not
  run for unmatched paths or assets. See the [README](../README.md#routing-and-rendering).
- [rbx.rb](../framework/rbx.rb) lowers tags to Ruby. For example, `<PostForm />`
  becomes a call to `PostForm.render`. HTML text and attribute values are
  escaped. Literal `require_relative` paths are resolved from the source
  view, and imported RBX files are compiled as needed.
- [http.rb](../framework/http.rb) serves routes and built assets over HTTP/1.1.
  Its [connection loop](../framework/http_server.rb) waits for sockets
  concurrently and preserves request order on each connection. During local
  development, requests run in a single process with one operations object.

In production the compiled executable supervises separate worker processes.
The supervisor accepts TCP connections and hands each socket once to the next
worker in rotation that can receive it through its private Unix socket. The
worker reads and writes HTTP directly on that connection. Each worker has two
handler slots by default, and the app initializes a separate operations object
for each slot. A slot runs one handler at a time. A disconnect leaves its
slot occupied until the handler finishes.

Each worker bounds its own queue of complete requests and returns HTTP 503
on overflow or expiry. The supervisor divides the configured queue budget
among the workers at startup. Since a keep-alive connection stays with one
worker, that worker can fill its queue while others have room. On SIGTERM or
Ctrl-C the supervisor closes the listener and gives active handlers a
deadline to finish.

Workers default to `SPINEL_WORKERS=1`. Scheduler-aware I/O can yield to
another handler slot while waiting. A blocking native call can occupy the
runtime thread. Set `SPINEL_WORKERS` to tune the runtime threads per process.

RBX preserves whitespace inside `<pre>` and escapes Ruby expressions there
as it does in ordinary HTML. The bodies of `<script>` and `<style>` are
literal source. For example, `<script>if (ready) { boot(); }</script>` keeps
the JavaScript braces. Pass dynamic values through escaped HTML attributes
and read them from JavaScript.

RBX compilation produces server source and an optional browser component
descriptor. The descriptor carries the generated Ruby path, component name,
and render owner directly to the WASM entry generator.

## Page metadata

A server page can declare metadata with `<Metadata />` inside its rendered RBX.
The tag contributes data to the layout and emits no HTML. Props become string
keys. Multiple declarations merge in render order, with later values taking
precedence for the same key.

A layout opts in by defining `self.render` directly with an optional
`metadata:` keyword. Nested layouts receive the same hash. Pages without
metadata use each layout's keyword default. Layouts choose how to render
metadata. Route handlers that call a layout directly can pass the keyword
themselves.

```ruby
# In the page's self.render method
<section>
  <Metadata title="About" description="Learn about this site." />
  <h1>About</h1>
</section>

# In layout.rbx
def self.render(content, request, metadata: {})
  title = metadata.fetch("title", "My site")
  # Render title and content in the layout.
end
```

## Not-found view

An optional root `app/not-found.rbx` defines a named module with a zero-argument
`self.render`. Facet renders it inside the root layout, when present, with status
404 for unmatched routes and pages that return nil. The root layout receives the
request in each case. A handler can return
`request.not_found` and chain response methods such as `.no_store`. Requests
accepting JSON and apps without the view receive the plain-text `Not found` 404.
When the view is configured, both representations include `Vary: Accept` so
caches distinguish them. Explicit responses and missing assets keep their own
behavior.

## Error view

An optional root `app/error.rbx` defines a named module with a zero-argument
`self.render` that returns a complete HTML document. Facet renders it with
status 500 when a request raises an unexpected exception, without applying any
layout. Requests accepting JSON, apps without the view, and failures while
rendering the view receive the plain-text `Internal server error` response.
The original exception is reported as usual; it is not passed to the view.
Explicit responses and HTTP protocol errors keep their own behavior.

## Application declaration

Declare `Application = Facet::Application.new(...)` in `application.rb`. The
`operations:` callable receives a services object with `database`, `jobs`,
`cache`, and `mailer` readers. HTTP handler slots and workers use the same
bundle API. A fresh database connection is opened for each slot or worker;
when configured, jobs use that connection. Sessions and rate limits receive the
same services object as the slot's operations.

`cache: :memory` shares a process-local store across handler slots;
`cache: :sql` builds a store on the slot or worker connection, inferring SQLite
or PostgreSQL. An omitted cache is nil; a custom store can be supplied directly.
`mail:` selects the [mail delivery mode](mail.md#configure-delivery) for
`services.mailer`. A custom `mailer:` callable takes no arguments and may return nil.
Admin commands open only the database. Workers use a separate
connection to claim and renew jobs. Job registries require a connection and
`require "facet/jobs"`.

The optional `database:` factory receives `(build, args)` and can replace the
default connection setup. Configure `session:`, `rate_limit_store:`, and
`reporting:` where the app uses those features.

## Environment values

Require `facet/environment` and use `Facet::Environment.new` to read the live
process environment through `[]` and `fetch`. Pass a hash-like source to the
constructor to use different values. `fetch` accepts a default or block, like
`ENV.fetch`. Apps choose the variables they need.

## Optional environment file

Set `FACET_ENV_FILE` in the process environment to explicitly select a file.
Relative paths resolve from the command's current directory. With the variable
unset, Facet does not look for a file. A missing or malformed selected file
fails the command. The CLI reads it before choosing a migration database; the
compiled server reads it before application configuration for web, worker,
migration, and job commands. `facet dev` passes the selection to its server.

Use one `KEY=value` assignment per line, optionally preceded by `export `.
Keys start with an ASCII letter or underscore and contain only ASCII letters,
digits, and underscores. Blank lines and lines beginning with `#` are ignored.
Values may be empty, unquoted without whitespace, quotes, or `#`, or enclosed
in single or double quotes. Quote a literal `#`; a whitespace-separated
trailing `#` starts a comment.
Quotes preserve their contents literally; there are no escapes, interpolation,
or shell execution. The last assignment in the file wins, but a value already
in the process environment wins over the file, including an empty value. Facet
parses the entire file before adding any values to the environment. Keep files
containing credentials out of version control.

## Mounted deployments

Set `FACET_BASE_PATH` to `/` (the default) or to a slash-separated path such as
`/my-app` when serving the app below a URL prefix. Segments may contain ASCII
letters, digits, `_`, `~`, `.`, and `-`, except a segment cannot be `.` or `..`.
A non-root value has no trailing slash. The same build can run at the root or
under a prefix by changing this setting. Configure the proxy to send the
original request path unchanged; Facet validates requests before stripping the
mount prefix for route lookup.

Set `FACET_ORIGIN` to the public scheme, host, and optional port, for example
`https://example.com` or `https://example.com:8443`. It is used to validate
write request origins and determine whether response cookies need `Secure`.
Facet uses the base path for its session cookie. App-defined cookies keep their
configured attributes. `Facet.path` and `Link` prefix checked route paths with
this runtime setting; the root route becomes `/my-app` without a trailing slash.
`Facet.asset_path("global.css")` and
`Facet.asset_path("adapters/markdown_preview.js")` generate mounted asset URLs
from paths relative to the assets directory. Literal URLs in HTML, responses,
form responses, and browser code remain as written. Generate URLs on the server
and pass them as props or JSON when client components need them.

## Configured database connections

By default, applications call `Facet::Database.from_env` for each connection.
`FACET_DATABASE` selects a SQLite path (including `:memory:`) or PostgreSQL URL.
An unset value returns nil, an empty value raises an error, and unsupported URL
schemes are rejected. SQLite reads `FACET_SQLITE_SYNCHRONOUS`, defaulting to
`FULL`. Set `sqlite_synchronous:` on the application to change that default.
`FACET_SQLITE_SYNCHRONOUS` overrides the app default in both startup and native migrations.

An app can supply a `database:` factory that opens its preferred connection.
Jobs and SQLite migrations report a missing connection if none is configured.
For standalone use, require `facet/database` and call `Facet::Database.from_env`;
it also accepts a custom `environment:`.

## SQLite connections

Apps can `require "facet/sqlite"` and call `Facet::SQLite.open(path)` from their
database setup. The app chooses its database path and can pass
`busy_timeout:` in milliseconds or `synchronous: "NORMAL"`. Facet defaults to a
100 ms lock wait, foreign key enforcement, and `FULL` durability with WAL on
patched SQLite engines.

The driver retries a busy statement and sleeps through Spinel between attempts.
A second request slot can run during that sleep. SQLite still allows one writer
at a time, and a request reports the database error if its lock wait expires.

## Migrations

Put SQL migrations in `migrations/` as `NNN_name.up.sql` and optional
`NNN_name.down.sql` pairs. Each app targets a single database engine. Both
`facet migrate [up | down [steps] | redo [steps] | status]` and the compiled
release `./build/server migrate [up | down [steps] | redo [steps] | status]`
default to `up`, with `down` and `redo` defaulting to 1 step. `status` lists
each migration's version, name, applied state, and whether a `.down.sql` file
is present.

`facet migrate` reads `FACET_DATABASE` (loading `FACET_ENV_FILE` first if set).
When `FACET_DATABASE` starts with `postgresql://` or `postgres://`, the CLI runs
PostgreSQL migrations directly from the app's `migrations/` directory.
Otherwise, it delegates to `./build/server migrate` for SQLite.

For SQLite, the native entry point embeds the ordered `.up.sql` and `.down.sql`
SQL from the app's root `migrations/` directory and dispatches `migrate` before
HTTP startup, supporting all four subcommands (`up`, `down`, `redo`, and
`status`) in the compiled release. The application database factory receives the
directory containing the release executable and command arguments. Development
builds pass the app's stable `build/` directory and serve assets from the active
build. The factory opens a fresh SQLite connection using the app's database
selection and connection setup. PostgreSQL apps can omit the factory and use
`facet migrate` with a PostgreSQL URL in `FACET_DATABASE` from the app
directory.

The SQLite runner uses an immediate transaction for each migration step. It
reads migration history under the write lock, and commits the SQL and the
version record together. It uses SQLite's authorizer to block transaction
control, savepoints, and attaching or detaching databases during migration SQL.

## Stylesheets

Put shared styles in `assets/global.css` and link `Facet.asset_path("global.css")` from the
layout head. Facet copies the file as written. Changes to CSS files trigger
the same rebuild and reload in `facet dev` as changes to RBX.

For styles scoped to a view or component, put a `.module.css` file next to
the RBX file and import it with a top-level declaration.

```ruby
import_css "./search.module.css", as: SearchStyles

module Search
  def self.render
    <form class={SearchStyles.search_field} />
  end
end
```

Give Lightning CSS exports names that are valid Ruby method identifiers,
such as `search_field`. Each RBX reference returns a scoped identifier string.
Use a class selector such as `.search_field` for the HTML `class` attribute and
an ID selector such as `#search_form` for the HTML `id` attribute. Each alias
belongs to its importing RBX file. Initial HTML and later browser renders
use the same identifiers. A class that uses local `composes` expands to a
space-separated class list.

Link `Facet.asset_path("modules.css")` in the layout head for pages using module styles.
Facet combines the imported modules into this stylesheet. Use standalone
stylesheets with local composition. The build rejects `@import`,
`@namespace`, and cross-file `composes` in CSS Modules. Asset URLs are
resolved by the browser relative to the combined stylesheet.

The packaged CLI includes Lightning CSS. CSS Modules use ordinary CSS
and require no Tailwind dependency. From a framework checkout, run
`npm ci` to install the native compiler on Apple Silicon macOS or x86-64 Linux.
Builds that only use global CSS can run without the CSS compiler.

## State and initial HTML

Ordinary `.rbx` views render on the server. Use arguments, fresh reads, and
local variables for a render. Assigning a Ruby variable on the server leaves
already delivered HTML alone. A variable stored on a module or class can
survive a request and be visible to another request in the same process.
Stateless server views are a convention today. Put durable data behind
repositories or sessions.

An imported `.client.rbx` file opts into the browser build. Use a class with
an instance `render` method that ends with one HTML root tag. The server creates
a temporary instance for the initial HTML. An optional `value:` prop goes to
`initialize`, and other keyword props go to `render`. When `value:` is omitted
or nil, the constructor is called without arguments.

For a client component, the initial HTML carries the mount
marker, the event bindings, and the starting props. The page's script loads
one Wasm instance per component type in the document. Each mounted copy gets
its own Ruby object. Props sent to the browser should contain only data the
browser can see.

## Browser events and lifecycle

Declare an event on an HTML element with a Ruby method symbol. The compiler
generates calls to the named methods. Handlers can take an event or no
arguments.

```ruby
def change_text(event)
  @text = event.value
end

def render
  <p>
    <input value={@text} on_input={:change_text} />
    <output>{@text.length}</output>
  </p>
end
```

The [event object](../framework/browser/event.rb) exposes `type` (the browser
event name), `value` (the target field's value or an empty string), `checked`
(a boolean), and `key` (the key name or an empty string). Call `event.prevent_default` in a
native event handler to cancel the browser's default action when the event is
cancelable and the component is ready. Events received while the component is
mounting are delivered after it is ready, too late to cancel their default action.
Adapter emissions also receive an event object, but cannot cancel a DOM event.

- `mounted` is optional. It runs in the browser after the Ruby object is
  created and before its first browser render.
- `unmounted` is optional. It runs when a mounted component is removed or
  replaced within the document, before the bridge releases the Ruby object.
  Page navigation and tab closure can tear down the document directly.

A declared handler can change instance variables directly. The browser calls
`render` after the handler finishes. The [bridge](../framework/browser/runtime.js)
compares the new HTML with the previous rendered HTML and skips patching
when they match. For changed HTML, morphdom updates the existing DOM. The
bridge can also skip individual subtrees when they match.

Use `ref={:title}` on a native HTML element in a client component, then call
`ref(:title).focus` from `mounted`, an event handler, or a response handler.
The name must be a literal simple Ruby symbol. Focus runs after the component's
next render and DOM update, including when the markup did not change. Multiple
focus requests in one update keep only the last. The component can target its
root or its own descendants; elements inside nested components belong to those
components. A missing, ambiguous, detached, or non-focusable target is ignored,
and the request is discarded rather than retried on a later render. Each mounted
instance has its own requests.

Use `puts` in a client component to log to the browser console. The Wasm
loader forwards standard output to `console.log` and standard error to
`console.error`.

```ruby
puts "type=#{event.type} value=#{event.value.inspect} checked=#{event.checked} key=#{event.key.inspect}"
```

## JavaScript adapters

A client component can give a JavaScript library ownership of an HTML
container's descendants. Declare the adapter with a literal name that starts
with a lowercase letter and contains only lowercase letters, digits and
underscores.

```ruby
def render
  <div js_adapter="markdown_preview" options={{"source" => @body}} on_copied={:preview_copied}></div>
end

def preview_copied(event)
  @copied = event.detail.fetch("copied")
end
```

Put the ES module in `assets/adapters/markdown_preview.js` in the app. Facet
copies the module into each build and serves it from the app's origin. The
browser loads it when its container is rendered in a mounted client component.
Use a bare import for a [pinned JavaScript package](../README.md#browser-javascript-packages).
The build embeds the app's import map wherever a server view renders
`<JavaScriptImportMap />`. Place it once in the document head before module
scripts. Component browser tests receive the same import map before the bridge
loads.

Export a `mount(container, options, emit)` function that initializes the
container and returns an object with `update(options)` and `destroy()` methods.
Use `update` to react to changes in the JSON-serialized options and
`destroy` to release listeners and other resources. The default options are
an empty object. Ruby can patch the container's attributes while it is
mounted. Keep markup that Ruby needs to update outside the container.

Call `emit("copied", { copied: true })` to deliver a JSON payload to a handler
declared on that same container. Bindings on an adapter container listen for
adapter emissions. Native event bindings belong on other elements. Use a
hyphenated JavaScript event name for an underscored RBX binding, such as
`emit("item-picked", payload)` with `on_item_picked={:picked}`.

Facet destroys the adapter when the container disappears, the adapter name
changes or the owning component unmounts. Use the container passed to
`mount` to scope DOM changes to that adapter instance.

## Form responses

Add `on_response={:submitted}` to a client component's `<form method="post">`
to enhance its submission. Once that component is ready, the browser bridge
sends the URL-encoded fields to the form's same-origin action URL with
`Accept: application/json`. A form without the binding or with an unavailable
client component submits normally.

Optionally add `on_request_start={:saving}` beside `on_response` on the form.
The literal symbol names an instance method with no parameters. It runs once
when an eligible submission is accepted, after the browser captures the fields
and submitter overrides. Repeated submissions of the pending form are ignored.
Use the hook to set per-instance pending state and clear it in the response
handler. The response goes to the submitting component instance even if its
form is removed, replaced, or moved. Unmounting the instance suppresses it.

A `route.rb` POST handler receives one `request`. Use
`Facet::FormResponse.redirect(request, location)` for a 303 native redirect or
a 200 JSON response containing `location`. For validation failures, use
`Facet::FormResponse.invalid(request, errors: errors) { fragment }`, where
`errors` maps field names to arrays of messages. It returns 422 JSON for an
enhanced form or renders the block as 422 HTML for a native form. The block is
only evaluated for HTML. Add `.no_store` when the response contains private data.
Both paths can use the same operation. The client handler receives `response.status` and `response.body`,
including JSON bodies on `422`. Status `0` indicates the bridge could not
obtain a JSON response. Call `response.navigate(path)` to navigate within
the same site after handling the response.

Read submitted fields from `request.form`, a `Facet::FormData` hash. PUT and
PATCH require an explicit Content-Length and
URL-encoded Content-Type even for an empty body. DELETE accepts an absent or
zero Content-Length without a Content-Type. GET and empty submissions expose an
empty `Facet::FormData`. A body follows the same form rules. Every write requires
the configured Origin.
For a submission such as
`tag=ruby&tag=wasm`, `form["tag"]` and `form.fetch("tag")` return `"wasm"`.
Use `form.get_all("tag")` for all submitted values in order, including duplicates
and empty strings. A missing name returns an empty array from `get_all`.

## Verification

Run `bin/test` for framework tests. The suite exercises the compiler and
routing through small fixtures. For browser behavior, build the posts app
and check in Safari that initial HTML is correct, each field updates on its
own, and typing keeps focus and the caret.

## Development builds

`facet dev [port]` uses Spinel’s incremental native compilation at optimization level
zero. Each running dev session has its own temporary compiler cache. For browser
components, Spinel still generates C so changes to imported Ruby code are
included. Facet.rb reuses the linked WASM when the C, header, host adapter, build
recipe, runtime archive, and package objects match. The cache keeps the latest
successful link for each component. Restart the dev server after replacing the
toolchain. `facet build` uses Spinel’s release defaults.

## Component requests

In a client component, call `request.get("/api/search", query: {"q" => text}, as: :json, on_response: :received)`
from an event handler or from `mounted`. The browser encodes the optional
query hash and fetches JSON from the same origin. Define the named callback
as an instance method taking a response. Its `status` and `body` follow the form
response convention, including status zero and a nil body for failures.
The component renders again after the callback.

For a write, call `request.post("/api/posts/42", fields: {"action" => "publish"}, on_response: :published)`
from a mounted component. The browser sends the fields as an
`application/x-www-form-urlencoded` body using `URLSearchParams` and asks for
JSON. The named instance method receives the same response interface as GET.
For parsed JSON, the response retains the HTTP status, including `422`. The
component renders again after the callback. Use `response.navigate(path)`
for same-origin navigation after success. Keep a native form action and submit
button in initial HTML when a request needs to work without Wasm.

Each mounted instance has independent request slots for GET and POST. Pass a
runtime Ruby symbol such as `slot: :search` to name a slot; omitting `slot:`
(or passing nil) uses the unnamed slot, which is distinct from `slot: :default`.
A new GET replaces the active GET in the same slot and suppresses its callback.
A pending POST keeps its slot until it completes; further POSTs in that slot
are skipped and logged with a console warning. Other slots and methods continue
independently. Track pending state to disable the control and clear it in the
callback. The bridge sends each accepted write once.

Call `request.cancel(method: :get, slot: :search)` or use `method: :post` to
cancel one slot; omit `slot:` to cancel the unnamed slot. Cancellation also
discards work queued in the current turn. Unmounting cancels all requests and
prevents their callbacks. Aborting a POST cannot roll back a write the server has
already received. Use initial server props for data already present in the page.

`request.operations` exposes the app's operations object. `request.params`
contains path parameters from directories such as `app/posts/[id]/`. For GET,
it also includes decoded query fields. A path parameter takes precedence over a
query field with the same name. For POST, PUT, PATCH, and DELETE, `request.params`
contains only path parameters.

## Request and response cookies

`request.cookie("name")` reads the unescaped cookie value for this request.
Missing and repeated names return an empty string.
Attach a single Set-Cookie header with
`Response.redirect("/account").with_cookie("name=value; Path=/; HttpOnly; SameSite=Lax")`.
Applications set cookie attributes and validate the token before resolving
identity. The HTTP adapter checks Host and requires the configured public Origin on
every POST, PUT, PATCH, and DELETE, including sign-in and sign-out. In production, an HTTPS public
origin adds Secure to response cookies even when the proxy reaches the app
over HTTP.

## Rate limits

Run `facet schema install rate-limits`, then build and migrate the app. Set
`rate_limit_store: :sql` to use the handler slot's database connection. A
custom callable receives the same services object used for the slot's
operations. Background workers build operations without a rate limit store.

```ruby
Application = Facet::Application.new(
  operations: ->(services) { AppOperations.new(services.database) },
  rate_limit_store: :sql
)

# In a route module with SETTINGS = { middleware: { throttle: :post } }
LOGIN_LIMIT = Facet::RateLimit.new('login', limit: 10, window: 60,
                                   key: ->(request) { request.params.fetch('account') })
def self.throttle(request)
  LOGIN_LIMIT.call(request)
end
```

Each policy has a stable nonempty string name, a positive integer count and
window in seconds, and a callable that derives the app's key from the request.
The store implements `consume(name, key, limit, window)` and must atomically
check and consume a permit across all connections and workers. Return nil for
an allowed request, or the positive integer seconds remaining, rounded up,
for a denied request. A denial returns plain HTTP 429 with `Retry-After` and
`Cache-Control: no-store`. Store errors follow normal request error handling.

## Sessions

Run `facet schema install sessions`, then build and migrate the app. Set
`session:` to a positive integer lifetime in seconds to use the handler
slot's database connection. A custom callable can return a
`Facet::SessionConfig` with another durable store. It receives the slot’s
services object. Workers build only operations.

```ruby
Application = Facet::Application.new(
  operations: ->(services) { AppOperations.new(services.database) },
  session: 14 * 24 * 60 * 60
)
```

In a handler, page, or layout, use `request.session["key"]`, `request.session["key"] = value`,
`request.session.delete("key")`, `request.session.regenerate`, and
`request.session.destroy`. Keys are strings and values must be supported by
the store's serialization. Regenerate clears the data and rotates the token.
Call it before setting identity after sign-in. Destroy revokes the session and
clears the cookie. Facet reserves the `session` cookie for these operations.

Use `request.session.fetch("key")` for a required value. A missing key raises
`KeyError`. With `fetch("key", default)` or `fetch("key") { |key| ... }`, a
missing key returns the fallback without storing it. Stored `nil` and `false`
are returned as written.

Facet saves changes once after the handler returns or the page and layouts finish
rendering. This includes redirects and generated 404 responses. Reads leave the
store unchanged. Expiry is fixed when
Facet creates the session. A handler's own writes may persist even if the
subsequent session save fails.

### Flash messages

Assign a value before returning a form redirect.

```ruby
request.flash[:notice] = "Draft created."
Facet::FormResponse.redirect(request, post_path).no_store
```

Flash accepts string or symbol keys and JSON-compatible values, including
`nil` and `false`. The returned form redirect queues all the assigned values
for its destination and replaces any pending flash in the session. Use a
same-origin path starting with a single slash. Facet matches the path the
browser requests, including its normalization of dot segments. Query strings
and fragments do not affect the match. Destinations outside the configured mount
are not queued.

Read flash during rendering on a GET to the destination. Pages and their
layouts get this behavior automatically. In a route handler, do any lookups
or writes first and wrap the view in `request.render`.

```ruby
# Look up post and owner before rendering.
request.render do
  notice = request.flash.fetch(:notice, nil)
  Response.html(PostDetail.render(
    post: post, owner: owner, error: '', title: post.title, body: post.body, notice: notice
  ))
end
```

`request.flash[:notice]` returns `nil` for a missing key. Use `fetch` for a
default or a fallback block, or to raise `KeyError` when a required key is
missing. Reads outside rendering return missing values. Assignments queue
values for the next request, so the request that assigns them cannot read
them back.

The same flash values are available throughout a render. Facet claims the
whole flash after saving the session if the render read a pending key and
the handler returns its successful response with a body. Discarded responses,
responses without a body, and exceptions leave flash pending. Other paths
and sessions leave it pending as well.

Keep render blocks that read flash limited to rendering. Facet may call the
block a second time without flash if another request claimed it first or if
the first render returns an error response with a body.

The store implements four methods. Stores used with flash also implement
the fifth method below.

- `load(digest)` returns nil or a hash with `"data"` (a hash) and
  `"expires_at"` (an integer timestamp).
- `replace(old_digest, new_digest, data, expires_at)` atomically deletes the
  old record, if present, and inserts the new one.
- `update_if_active(digest, changes, now)` applies the supplied string-keyed
  changes to an existing unexpired record and preserves its expiry. An entry
  is `[true, value]` to set a key or `[false, nil]` to delete it. Updates must
  merge independent changes and never recreate a revoked or expired record.
- `delete(digest)` revokes the session.
- `delete_value_if_active(digest, key, expected, now)` atomically removes the
  key only if its value equals `expected` and the record is unexpired. Return
  true when removed and false otherwise. Preserve other keys and expiry.

Digests are SHA-256 hashes of opaque cookie tokens. Stores must be shared by
all workers and survive restarts. The posts example stores session data as
JSON in SQLite or PostgreSQL.
