# Architecture

## Build and compilation

`facet build` calls [Facet::Build](../../framework/build.rb), which uses the modules in [framework/build/](../../framework/build/) to generate an app entry point, compile the native executable with Spinel, and compile browser components to Wasm.

Apps declare Facet and other Spinel dependencies in their own `spin.toml`. Both release and dev builds resolve native dependencies with `spin flags`. Native Ruby code can `require "facet"` to load the runtime, including `Response`, `Request`, and `Facet::FormData`. Browser entry points load `facet/browser` and use the resolved Ruby include paths for WASI. The build copies browser assets and compiles the C host adapter from the app's declared Facet runtime.

When SQLite's static archive is configured or bundled, native server and operation test builds pass its search path to Spinel before package search paths. Browser builds use the Ruby include paths alone.

### Development builds

`facet dev [port]` uses Spinel's incremental native compilation at optimization level zero. Each running dev session has its own temporary compiler cache. For browser components, Spinel still generates C so changes to imported Ruby code are included. Facet.rb reuses the linked WASM when the C, header, host adapter, build recipe, runtime archive, and package objects match. The cache keeps the latest successful link for each component. Restart the dev server after replacing the toolchain. `facet build` uses Spinel's release defaults.

## Route compiler and validation

[The route compiler](../../framework/build/routes.rb) discovers routes (`page.rbx`, `layout.rbx`, `route.rb`) in `app/`:

- Each page's `render(request)` and each handler method take one `Request`. Facet passes page HTML and the same request to each enclosing `render(content, request)`, from the innermost layout to the root.
- Generated `GET` dispatch passes decoded query fields to `Request#query_params` before merging path captures into `Request#params`. Captures take precedence in `params`. Other methods receive an empty `query_params` hash.
- A named module in `route.rb` can declare a literal `SETTINGS` hash with or without handler methods. Each directory applies settings independently to pages and handlers in that directory and its descendants, using the nearest declaration. Invalid declarations fail the build.
- Route middleware (`middleware` and `skip_middleware` in `SETTINGS`) removes inherited names first, then appends local declarations. The build validates all route modules, including settings-only directories, and emits direct calls to their public methods. Middleware runs from root to child, in declaration order within each directory, only for matched routes after request validation.
- Build-time route link checking scans compiled server RBX and non-hidden Ruby files under the app root (including `vendor/`, skipping `test/`, `node_modules/`, `build/`, and symlinked Ruby files) to validate `Facet.path` and `<Link>` patterns and `params:` keys.

See [Routing and HTTP](../guide/routing.md) for the consumer-facing routing rules.

## RBX compiler and browser bridge

- [rbx.rb](../../framework/rbx.rb) lowers RBX tags to Ruby (for example, `<PostForm />` becomes `PostForm.render`). Local function tags such as `<.UserAvatar />` lower to implicit-receiver `user_avatar()` calls with keyword props. HTML text and attribute values are escaped. Literal `require_relative` paths are resolved from the source view, and imported RBX files are compiled as needed.
- Paired module and local function tags lower to the same calls with an additional `children:` keyword carrying one `HTML::Fragment`, including for an empty pair. Mail, server, and client markup share fragment assembly, retaining metadata and script provenance when the receiver includes those children in its output. Markup lowering records the literal root opening insertion offset for client mount attributes; client root validation uses the original markup root positions.
- [html_keys.rb](../../framework/html_keys.rb) implements sibling keys as identity rather than props or HTML attributes. The compiler lowers keyed HTML and component tags to internal `data-ruby-key` markers on keyed elements and on every top-level element rendered by a keyed component. HTML and component `key` recognition is ASCII case-insensitive. Parent renders resolve sibling-local markers, omit markers for duplicate sibling keys, and emit a development-only `Facet warning:` through `Kernel.warn`; source `data-ruby-key` attributes and `key` on built-in tags are rejected at build time case-insensitively.
- RBX compilation produces server source and an optional browser component descriptor. The descriptor carries the generated Ruby path, component name, and render owner directly to the WASM entry generator.
- [client_entry.rb](../../framework/rbx/client_entry.rb) wraps each rendered client root with its resolved props during fragment assembly. [html_client_tree.rb](../../framework/html_client_tree.rb) serializes paired children that contain client roots as shallow templates in one table on the owning root. Template references come from assembled fragments. SSR emits visible HTML with mount references in descendant roots. The bridge scopes references to the owning element and resolves the current component's children at mount, including children that start hidden. Browser renders reuse the resulting fragment with references in descendant roots. Application props travel as opaque JSON from Ruby to Ruby so the bridge preserves their values and numeric precision. Explicit non-fragment children use a framework-generated envelope to keep them distinct from trusted fragments.
- The [event object](../../framework/browser/event.rb) wraps browser DOM events and adapter emissions.
- After all server views compile, the completed app-wide browser component list sets whether `<FacetRuntime />` emits the browser runtime script. The tag resolves its asset URL at render time using `Facet.asset_path`, including the configured base path. Standalone component renders without a server entry emit no runtime script; the component test mount page loads the bridge separately. The tag carries script provenance so an indirectly rendered mail view rejects it.
- The [browser bridge](../../framework/browser/runtime.js) loads one Wasm instance per component type in the document, manages per-instance Ruby state, compares rendered HTML with the previous render (skipping patching when identical, or updating via `morphdom`), coordinates focus refs, enhanced forms, and `GET`/`POST` component request slots, and drains `ruby.js(handle)` after `morphdom` `patch()`. [dom_keys.mjs](../../framework/browser/dom_keys.mjs) matches siblings by parent-scoped `data-ruby-key` markers, positional slots for unkeyed siblings, or `id` fallback. The bridge routes framework warnings from client stderr to `console.warn` through [stderr.mjs](../../framework/browser/stderr.mjs) and other stderr lines to `console.error`.
- The [Wasm host](../../framework/browser/host.c) accepts updates through a fixed 64 KiB input buffer. Mounts reuse that buffer when the UTF-8 props fit. Larger mounts get a temporary allocation that the bridge releases after the mount call. The bridge takes its view of Wasm memory after allocating because the allocation can grow memory.
- [client_js.rb](../../framework/browser/client_js.rb) implements `FacetClientJs`, `FacetClientJsObject`, and `FacetClientJsCallback`.
- [client_js_handlers.rb](../../framework/rbx/client_js_handlers.rb) validates literal `on_result:`, `on_error:`, and `js.callback` symbols at build time and checks zero- or one-argument dispatchability.
- [js_interop.mjs](../../framework/browser/js_interop.mjs) runs queued JS interop commands against `globalThis`, ES module imports, element refs, and per-component object handles.

## HTTP server and worker model

[http.rb](../../framework/http.rb) serves routes and built assets over HTTP/1.1. Its [connection loop](../../framework/http_server.rb) waits for sockets concurrently and preserves request order on each connection. During local development, requests run in a single process with one operations object.

In production, the compiled executable supervises separate worker processes. The supervisor accepts TCP connections and hands each socket once to the next worker in rotation that can receive it through its private Unix socket. The worker reads and writes HTTP directly on that connection. Each worker has two handler slots by default, and the app initializes a separate operations object for each slot. A slot runs one handler at a time; a disconnect leaves its slot occupied until the handler finishes.

Each worker bounds its own queue of complete requests and returns HTTP 503 on overflow or expiry. The supervisor divides the configured queue budget among the workers at startup. Since a keep-alive connection stays with one worker, that worker can fill its queue while others have room. On `SIGTERM` or `Ctrl-C`, the supervisor closes the listener and gives active handlers a deadline to finish.

Workers default to `SPINEL_WORKERS=1`. Scheduler-aware I/O can yield to another handler slot while waiting. A blocking native call can occupy the runtime thread. Set `SPINEL_WORKERS` to tune the runtime threads per process.

## Embedded migrations

For both SQLite and PostgreSQL, [BuildServerEntry](../../framework/build/server_entry.rb) embeds the ordered `.up.sql` and optional `.down.sql` SQL from the app's root `migrations/` directory into the native entry point and dispatches `migrate` before HTTP startup, supporting `up`, `down`, `redo`, and `status` in the compiled release (`facet migrate` delegates to `./build/server migrate`). The application database factory receives the directory containing the release executable and command arguments (development builds pass the app's stable `build/` directory).

[Facet::Migrations](../../framework/facet/migrations.rb) routes `Facet::Postgres` connections to [Facet::PostgresMigrations](../../framework/facet/postgres_migrations.rb) and SQLite connections to [Facet::SQLiteMigrations](../../framework/facet/sqlite_migrations.rb), sharing command parsing, target selection, and status formatting through [Facet::MigrationRunner](../../framework/facet/migration_runner.rb). Both engines commit each migration step and its `facet_schema_migrations` record together:

- The SQLite runner uses an immediate transaction for each migration step, reads migration history under the write lock, and uses SQLite's authorizer to block transaction control, savepoints, and attaching or detaching databases during migration SQL.
- The PostgreSQL runner serializes migrations with an advisory lock and executes each migration step in a transaction inside a `DO` block to forbid migration-level `COMMIT` and `ROLLBACK`.
