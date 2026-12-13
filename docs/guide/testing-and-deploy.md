# Testing and deployment

## App tests

Put named tests in `*_test.rb` files under `test/operations/`, `test/routes/`, and `test/components/`. Run `facet test` from the app directory, or pass a path such as `facet test test/operations/posts_test.rb` to run a single file.

All suites use `test("name") { ... }`, `assert_equal(expected, actual)`, and `assert_includes(collection, value)`. An assertion failure names the test and assertion and exits with a failure status.

- **Operation tests** import the code they exercise and run without app startup. Facet compiles the selected files into one native Spinel executable and runs each file in its own process. Each process starts with `FACET_ENV=test` and no `FACET_DATABASE`. If a test process fails, Facet reports the file's path, runs the remaining files, and exits with a failure status.
- **Route tests** run against the compiled app. Each call to `browser_session` gives a client with its own cookies. Use `session.get("/path")` or `session.post("/path", form: {"field" => "value"})` (both accept `accept: :json`) and inspect `status`, `body`, or `json`. Facet sets `FACET_DATABASE` to a temporary SQLite database, runs the compiled server's migration command, and starts the server against that database, removing it after the suite.

If operation tests define separate helper classes or standalone helper modules with the same constant path, Facet gives them generated names in the suite executable. This includes qualified declarations such as `class Helpers::Fixture`, classes nested inside module blocks, and helpers loaded from the app's `test/` directory through literal `require_relative` imports. Refer to helpers directly in tests and support files. Use unique helper names when code looks up classes by name or checks their names at runtime.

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

All route servers in a run reuse one compiled executable. Each block starts a separate process on a dynamic port with a fresh migrated SQLite database. Use `server.origin` for the base URL and `server.database` for the database path. Each call to `server.browser_session` creates a client with its own cookies. Facet stops the process and removes its temporary files when the block ends, even if it raises.

Environment overrides apply to migration and server startup. Set a key to `nil` to remove it, even when an environment file supplies it. Facet controls `FACET_ENV`, `FACET_DATABASE`, `FACET_BIND`, and `FACET_PORT` for every test server.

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

Mount tests use Safari WebDriver by default. Enable Safari's **Allow Remote Automation** setting before running them. To use Safari Technology Preview, set `FACET_WEBDRIVER` to its `safaridriver` executable. In CI, install matching versions of Chrome or Chromium and ChromeDriver, put `chromedriver` on `PATH`, and run `FACET_BROWSER=chrome facet test` for headless execution. Facet starts and stops the driver and browser session automatically. To use an already running local driver, set `FACET_WEBDRIVER_URL` to its `http://127.0.0.1:PORT` address.

## Production builds and deployment

Run `facet build` to produce the native server and browser assets in the app's ignored `build/` directory. Build for the deployment machine's OS and architecture, then deploy the directory together. Install the CLI and Spinel on the build machine.

Run `FACET_ENV=production ./build/server` with the app's production configuration to start the supervisor and its four workers, each with two handler slots. Set `SPINEL_WORKERS` to tune the runtime threads per process (defaults to `1`). See the [posts demo](../../examples/posts/README.md#run-the-release-locally) for an example of production settings.

### Container deployment

To build and ship an app as a Linux container without installing Spinel locally, use a two-stage Dockerfile based on `ghcr.io/gosukiwi/facet-builder:2026.11.29`:

1. Build stage: Run `facet build` inside `ghcr.io/gosukiwi/facet-builder:2026.11.29`, which pre-bundles Portable Ruby, WASI SDK, Spinel, and static SQLite.
2. Runtime stage: Copy `build/server` and `build/assets/` into a slim Linux image with `ca-certificates` and `libssl3t64`, set `FACET_ENV=production`, `FACET_BIND=0.0.0.0`, and `FACET_PORT=3000`, and use `ENTRYPOINT ["/app/server"]`.

Run database migrations, the web server, and optional background workers from that same image:

```sh
docker run --rm -v app-data:/data my-app migrate
docker run -d -v app-data:/data -p 3000:3000 -e FACET_ORIGIN=https://example.com my-app
docker run -d -v app-data:/data my-app worker
```

Stop the server with a grace period (for example, `docker stop --time 25`) so active requests finish before `SIGTERM` exits. See [examples/posts/Dockerfile](../../examples/posts/Dockerfile) and [Run in a container](../../examples/posts/README.md#run-in-a-container) for a complete example with Podman.

## Mounted deployments

Set `FACET_BASE_PATH` to `/` (the default) or to a slash-separated path such as `/my-app` when serving the app below a URL prefix. Segments may contain ASCII letters, digits, `_`, `~`, `.`, and `-`, except a segment cannot be `.` or `..`. A non-root value has no trailing slash. The same build can run at the root or under a prefix by changing this setting. Configure the proxy to send the original request path unchanged; Facet validates requests before stripping the mount prefix for route lookup.

Set `FACET_ORIGIN` to the public scheme, host, and optional port, for example `https://example.com` or `https://example.com:8443`. It is used to validate write request origins and determine whether response cookies need `Secure`. Facet uses the base path for its session cookie; app-defined cookies keep their configured attributes.

`Facet.path` and `Link` prefix checked route paths with `FACET_BASE_PATH` (the root route becomes `/my-app` without a trailing slash). `Facet.asset_path` generates mounted asset URLs from paths relative to the assets directory. Literal URLs in HTML, responses, form responses, and browser code remain as written; generate URLs on the server and pass them as props or JSON when client components need them.
