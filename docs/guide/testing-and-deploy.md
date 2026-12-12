# Testing and deployment

## App tests

Put named tests in `*_test.rb` files under `test/operations/`, `test/routes/`, and `test/components/`. Run `facet test` from the app directory, or pass a path such as `facet test test/operations/posts_test.rb` to run a single file.

All suites use `test("name") { ... }`, `assert_equal(expected, actual)`, and `assert_includes(collection, value)`. An assertion failure names the test and assertion and exits with a failure status.

- **Operation tests** import the code they exercise and run as native Spinel programs without app startup.
- **Route tests** run against the compiled app. Each call to `browser_session` gives a client with its own cookies. Use `session.get("/path")` or `session.post("/path", form: {"field" => "value"})` (both accept `accept: :json`) and inspect `status`, `body`, or `json`. Facet sets `FACET_DATABASE` to a temporary SQLite database, runs the compiled server's migration command, and starts the server against that database, removing it after the suite.

### Component tests

Mirror component paths under `test/components/` (for example, `components/forms/search_field.rbx` maps to `test/components/forms/search_field_test.rb`). Put render checks in `test("name")` and browser checks in `browser_test("name")` in the same file. Facet starts the browser when a test first calls `mount`.

Use `require_component "components/post_form.client.rbx"` to import an RBX file relative to the app directory.

- **Render tests** call `render(PostForm, value: {"title" => "asd", "body" => ""})` to inspect initial HTML without a browser or driver. `view.html` returns the markup, `view.field("Title").value` reads the value associated with a wrapping label, a `for` label, or `aria-label`, and `view.output("Title character count").text` reads the labeled output.
- **Mount tests** call `mount(PostForm)`. Each call within a test adds an instance to the same browser page, and a handle scopes lookups to that instance. `form.field("Title").fill_in("Ruby")` uses browser keyboard input. Pass `wait_for: "4 characters"` to `output.text` to wait up to five seconds before comparing.

Mount tests use Safari WebDriver by default. Enable Safari's **Allow Remote Automation** setting before running them. To use Safari Technology Preview, set `FACET_WEBDRIVER` to its `safaridriver` executable. In CI, install matching versions of Chrome or Chromium and ChromeDriver, put `chromedriver` on `PATH`, and run `FACET_BROWSER=chrome facet test` for headless execution. Facet starts and stops the driver and browser session automatically. To use an already running local driver, set `FACET_WEBDRIVER_URL` to its `http://127.0.0.1:PORT` address.

## Production builds and deployment

Run `facet build` to produce the native server and browser assets in the app's ignored `build/` directory. Build for the deployment machine's OS and architecture, then deploy the directory together. Install the CLI and Spinel on the build machine.

Run `FACET_ENV=production ./build/server` with the app's production configuration to start the supervisor and its four workers, each with two handler slots. Set `SPINEL_WORKERS` to tune the runtime threads per process (defaults to `1`). See the [posts demo](../../examples/posts/README.md#run-the-release-locally) for an example of production settings.

## Mounted deployments

Set `FACET_BASE_PATH` to `/` (the default) or to a slash-separated path such as `/my-app` when serving the app below a URL prefix. Segments may contain ASCII letters, digits, `_`, `~`, `.`, and `-`, except a segment cannot be `.` or `..`. A non-root value has no trailing slash. The same build can run at the root or under a prefix by changing this setting. Configure the proxy to send the original request path unchanged; Facet validates requests before stripping the mount prefix for route lookup.

Set `FACET_ORIGIN` to the public scheme, host, and optional port, for example `https://example.com` or `https://example.com:8443`. It is used to validate write request origins and determine whether response cookies need `Secure`. Facet uses the base path for its session cookie; app-defined cookies keep their configured attributes.

`Facet.path` and `Link` prefix checked route paths with `FACET_BASE_PATH` (the root route becomes `/my-app` without a trailing slash). `Facet.asset_path` generates mounted asset URLs from paths relative to the assets directory. Literal URLs in HTML, responses, form responses, and browser code remain as written; generate URLs on the server and pass them as props or JSON when client components need them.
