# Testing and deployment

## App tests

Run `facet test` in the app root. To run one file, pass its path, for
example `facet test test/operations/posts_test.rb`. Name files `*_test.rb`.

| Directory | What to test |
| --- | --- |
| `test/operations/` | Business rules and database writes without starting a server. |
| `test/routes/` | Requests to the compiled app over HTTP. |
| `test/components/` | Rendered HTML and [interactions in a browser](#component-tests). |

All suites support `test("name") { ... }`, `assert_equal(expected, actual)`
and `assert_includes(collection, value)`. A failed assertion identifies the
test and makes the command exit with a failure status.

### Operation tests

Facet compiles the selected files once and runs each file in its own process
with `FACET_ENV=test` and no `FACET_DATABASE`. If a process fails, Facet
reports the file and continues with the rest.

Use unique names for helpers that inspect class names at runtime. Facet
renames conflicting helper classes and standalone modules in the compiled
suite, including nested and qualified names and helpers loaded from `test/`
by literal `require_relative` imports. Direct references keep working.

### Route tests

Each call to `browser_session` gives you a new cookie jar. Sessions share
the default server and its temporary SQLite database. Facet runs migrations
before the tests and removes the database afterward.

Use `session.get("/path")` or `session.post("/path", form: {"field" => "value"})`.
Both accept `accept: :json`. Read `status`, `body` or `json` on the response.

### Isolated route servers

Use `with_test_server(env: {...})` when a route scenario needs its own app configuration or database. For example, you can pass the client ID from an OAuth fixture that your app manages.

```ruby
test "uses a configured client" do
  with_test_server(env: {"OAUTH_CLIENT_ID" => "test-client"}) do |server|
    response = server.browser_session.get("/")
    assert_equal 200, response.status
  end
end
```

Facet reuses the compiled executable. Each block gets its own server
process, port and migrated SQLite database. When the block ends, Facet
stops the process and removes its files, even if the block raises.

- `server.origin` is the local URL.
- `server.database` is the database path.
- `server.browser_session` creates a client with its own cookies.

The `env:` settings apply to migrations and startup. Set a key to `nil`
to remove it, even if an environment file sets it. Facet controls
`FACET_ENV`, `FACET_DATABASE`, `FACET_BIND` and `FACET_PORT`.

An isolated server can set `FACET_BASE_PATH` and `FACET_ORIGIN` independently. This example uses both for an app with a health check mounted under `/chanchito`.

```ruby
with_test_server(env: {
  "FACET_BASE_PATH" => "/chanchito",
  "FACET_ORIGIN" => "https://budget.example.test"
}) do |server|
  response = server.browser_session.get("/chanchito/health")
  assert_equal 200, response.status
end
```

The app can combine `FACET_ORIGIN` with `Facet.path("/auth/google/callback")` to build `https://budget.example.test/chanchito/auth/google/callback`. The client still connects to `server.origin`, a local address such as `http://127.0.0.1:49152`. It sends the exact path you supply, so include the base path. POST requests use the local origin.

All test servers ignore shell and environment-file values for these two settings. If you omit them, the base path defaults to `/` and the public origin is unset. Explicit `nil` removes either variable. The server uses `/` when the base path is unset and validates any supplied base path at startup.

### Component tests

Mirror component paths under `test/components/` (for example, `components/forms/search_field.rbx` maps to `test/components/forms/search_field_test.rb`). Put render checks in `test("name")` and browser checks in `browser_test("name")` in the same file. Facet starts the browser when a test first calls `mount`.

Use `require_component "components/post_form.client.rbx"` to import an RBX file relative to the app directory.

- **Render tests** call `render(PostForm, value: {"title" => "asd", "body" => ""})` to inspect initial HTML without a browser or driver. `view.html` returns the markup, `view.field("Title").value` reads the value associated with a wrapping label, a `for` label, or `aria-label`, and `view.output("Title character count").text` reads the labeled output.
- **Mount tests** call `mount(PostForm)`. Each call within a test adds an instance to the same browser page, and a handle scopes lookups to that instance. `form.field("Title").fill_in("Ruby")` uses browser keyboard input. Pass `wait_for: "4 characters"` to `output.text` to wait up to five seconds before comparing.

#### Choose a browser

- **Safari** is the default. Enable **Allow Remote Automation** in Safari's Develop menu.
- **Safari Technology Preview** uses its own `safaridriver`. Set `FACET_WEBDRIVER` to the executable path.
- **Chrome or Chromium** runs headless. Install a matching ChromeDriver and run `FACET_BROWSER=chrome facet test`.

Facet starts and stops the driver and browser session. To use a running
local driver, set `FACET_WEBDRIVER_URL` to its URL, such as
`http://127.0.0.1:4444`.

## Production builds and deployment

Run `facet build` to produce the native server and browser assets in the app's ignored `build/` directory. Build for the deployment machine's OS and architecture, then deploy the directory together. Install the CLI and Spinel on the build machine.

Run `FACET_ENV=production ./build/server` with the app's production configuration to start the supervisor and its four workers, each with two handler slots. Set `SPINEL_WORKERS` to tune the runtime threads per process (defaults to `1`). See the [posts demo](../../examples/posts/README.md#run-the-release-locally) for an example of production settings.

### Container deployment

To build and ship an app as a Linux container without installing Spinel locally, use a two-stage Dockerfile based on `ghcr.io/gosukiwi/facet-builder:2026.11.29`:

1. Build stage: Run `facet build` inside `ghcr.io/gosukiwi/facet-builder:2026.11.29`, which pre-bundles Portable Ruby, WASI SDK, Spinel, and static SQLite.
2. Runtime stage: Copy `build/server` and `build/assets/` into a slim Linux image with `ca-certificates` and `libssl3t64`, set `FACET_ENV=production`, `FACET_BIND=0.0.0.0`, and `FACET_PORT=3000`, and use `ENTRYPOINT ["/app/server"]`.

Use the same image and database volume for migrations, the web server and any background workers.

```sh
docker run --rm -v app-data:/data my-app migrate
docker run -d -v app-data:/data -p 3000:3000 -e FACET_ORIGIN=https://example.com my-app
docker run -d -v app-data:/data my-app worker
```

Stop the server with a grace period (for example, `docker stop --time 25`) so active requests finish before `SIGTERM` exits. See [examples/posts/Dockerfile](../../examples/posts/Dockerfile) and [Run in a container](../../examples/posts/README.md#run-in-a-container) for a complete example with Podman.

## Mounted deployments

To serve the app at `https://example.com/my-app`, keep the host and the
mount path separate.

```sh
export FACET_ORIGIN=https://example.com
export FACET_BASE_PATH=/my-app
```

The default base path is `/`. Segments may contain ASCII letters, digits, `_`, `~`, `.`, and `-`, except a segment cannot be `.` or `..`. A non-root value has no trailing slash. The same build can run at the root or under a prefix by changing this setting.

Configure the proxy to send the original request path unchanged. Facet validates requests before stripping the mount prefix for route lookup.

Set `FACET_ORIGIN` to the public scheme, host, and optional port, for example `https://example.com` or `https://example.com:8443`. It is used to validate write request origins and determine whether response cookies need `Secure`. Facet uses the base path for its session cookie. App-defined cookies keep their configured attributes.

`Facet.path` and `Link` prefix checked route paths with `FACET_BASE_PATH` (the root route becomes `/my-app` without a trailing slash). `Facet.asset_path` generates mounted asset URLs from paths relative to the assets directory. Literal URLs in HTML, responses, form responses, and browser code remain as written. Generate URLs on the server and pass them as props or JSON when client components need them.
