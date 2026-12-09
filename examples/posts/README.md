# Posts example

This publishing app demonstrates Facet.rb as a consumer. Guests can read and search published posts. Authors can create private drafts and publish, edit, or delete their own posts. See the [publishing glossary](GLOSSARY.md) for the app's vocabulary.

## Run locally

Install the [Facet CLI and pinned Spinel toolchain](../../README.md#install-the-cli). When using the framework source checkout, follow the [checkout setup](../../docs/distribution.md#develop-from-a-checkout) and put its `bin/` on your path.

Unless stated otherwise, run commands in this README from the posts app directory. In the repository, that is `examples/posts/`, whose manifest already points to the local framework. If you copy the app elsewhere, omit `build/`, change the `facet` dependency path in `spin.toml` to the output of `facet runtime-path`, and run `spin lock`.

```sh
facet build
cp .env.example .env
mkdir -p -m 700 tmp/welcome-mail
export FACET_ENV_FILE=.env
facet migrate
facet dev
```

Open [Posts](http://127.0.0.1:3000/posts). Use `facet dev 4000` to choose another port. To serve the compiled release, run `./build/server`.

Start with a fresh database. Older prototype posts have no author IDs. Edit `.env`
to choose a different database, or export `FACET_DATABASE` to override it.
Use the same `FACET_ENV_FILE` in terminals running the server and worker.
For migrations, `FACET_DATABASE` takes precedence over an explicit database
argument for both SQLite and PostgreSQL; the argument is used when it is unset.

Login accepts five POST attempts per normalized email address in a 60-second
window, including successful attempts. Email addresses are trimmed and folded
to lowercase, then hashed for the shared rate-limit store; blank and missing
addresses share a limit. Further attempts receive HTTP 429 with `Retry-After`.
GET requests and signup are unaffected. Run `facet migrate` before starting an
upgraded release so migration `006` creates the shared rate-limit table.

## Run in a container

From the repository root, build the Linux amd64 image from source. It contains
the compiled server, assets, and a compatible runtime. A native amd64 builder
is recommended for this deployment target. Apple Silicon requires amd64
emulation, and a cold source build can take substantially longer.

```sh
podman build --platform linux/amd64 -f examples/posts/Dockerfile -t facet-posts .
podman volume create facet-posts-data
podman run --rm --platform linux/amd64 -v facet-posts-data:/data:U facet-posts migrate
podman run --rm -d --name facet-posts --platform linux/amd64 \
  -v facet-posts-data:/data:U -p 127.0.0.1:3000:3000 \
  -e FACET_ORIGIN=http://127.0.0.1:3000 facet-posts
```

Open [Posts](http://127.0.0.1:3000/posts) or check
[health](http://127.0.0.1:3000/health). The named volume persists the SQLite
database at `/data/posts.sqlite3`. The `:U` option adjusts volume ownership to
match the container's UID and GID.
Stop the server with `podman stop --time 25 facet-posts`, which sends SIGTERM
and allows time for a graceful shutdown. Recreate it with the same `podman run`
command and volume to retain posts and sessions. For an upgrade, stop the server
and any separate worker before running migrations, then start the new release.

To run the app's optional job worker as a separate process, use the same image,
volume, and applicable app settings as the server:

```sh
podman run --rm -d --name facet-posts-worker --platform linux/amd64 \
  -v facet-posts-data:/data:U facet-posts worker
```

Pass shared app settings with `-e` to both processes. Only the HTTP server
needs `FACET_ORIGIN` and a published port. Stop the worker with
`podman stop --time 25 facet-posts-worker`. See the [jobs guide](../../docs/jobs.md)
and [release settings](#run-the-release-locally) for configuration and lifecycle details.

## App structure

```text
examples/posts/
  spin.toml                        # Declare the app's Spinel dependencies
  application.rb                    # Read app configuration and wire operations
  app/
    layout.rbx                      # Shared page layout
    page.rbx                        # GET /
    account/page.rbx                # GET /account
    posts/
      page.rbx                      # GET /posts
      route.rb                      # POST /posts
      [id]/page.rbx                 # GET /posts/:id
      [id]/route.rb                 # POST /posts/:id
      mine/route.rb                # GET /posts/mine
    api/posts/route.rb              # GET and POST /api/posts
  components/
    post_form.client.rbx            # Form submission and inline validation
    post_link.rbx
  config/javascript.json            # JavaScript pins for browser adapters
  migrations/001_create_posts.sql   # Create the posts table
  models/post.shared.rb             # Plain Ruby data for server and browser use
  operations/posts.rb
  repositories/posts.rb
  test/operations/posts_test.rb     # Call operations directly
  test/routes/drafts_test.rb        # Exercise drafts over HTTP
  test/components/
    post_form_test.rb              # Check initial HTML and browser behavior
  build/                            # Generated and gitignored
```

At startup, [application.rb](application.rb) opens the selected database and wires the accounts and posts operations. Pages and handlers call those operations. Repositories own the SQL and map returned rows to models.

`models/post.shared.rb` can compile for the server and browser. When a client
needs a post, send its field values as data and construct a new `Post` in the
browser. The `.shared.rb` suffix is a convention today.

The draft form owns its title and body values and character counts. The server
includes both values in the initial HTML. After the form mounts, editing either
field updates its count. Validation displays all server errors beside their fields; enhanced submission
focuses the first invalid field. Ordinary form submission works without JavaScript.
Choose **Show Markdown preview** to preview the draft body or **Copy preview**
to copy the rendered text. The preview loads a version-pinned Markdown-it
module from jsDelivr in the browser with raw HTML disabled. The layout embeds
the import map from [config/javascript.json](config/javascript.json) for the
adapter's bare import. Run `facet js update markdown-it` from this directory
to refresh the committed version within its recorded range.

Shared styles live in `assets/global.css`; component-specific styles live in colocated `.module.css` files. The root layout links both generated stylesheets.

## Author accounts

After applying the migrations and starting the example, open `/account` and
choose **Create account**. Enter an email and a password of at least eight
characters. The app signs you in and returns to your account page. **Sign out**
revokes that browser session. Use **Sign in** to return with the same email
and password.

Passwords use a unique random salt and PBKDF2-HMAC-SHA256 with 600,000
iterations. The browser receives a 256-bit random token in a host-only,
HttpOnly, SameSite=Lax cookie scoped to the app. The database stores its
SHA-256 digest and a 14-day expiry. The example serves plain HTTP on loopback.

The app stores Facet sessions in SQLite or PostgreSQL. Routes use
`request.session` for author identity and rotate the token on sign-in. Apply
migration 004 before deploying the updated app. It preserves existing sessions.
See the [session API and store contract](../../docs/framework.md#sessions).

### Welcome email

The app reads database and mail settings through `Facet::Environment` and the
Facet mail factory. Values are read when needed, so database-only commands do
not require mail configuration. Ruby callers can supply another hash-like source.

Mail delivery is disabled when `POSTS_MAIL_MODE` is unset or `off`. In
`preview` or `smtp` mode, signing up
creates the account and queues a welcome email in the same database
transaction. Signup can complete while the mail worker is offline. These
modes require a bare ASCII address that Facet Mail accepts for new accounts.
Existing authors can still sign in with their registered addresses. The app
creates its mailer on the first delivery attempt.

To preview mail locally, create a directory and configure the web process from
the posts app directory:

```sh
mkdir -p -m 700 "$PWD/tmp/welcome-mail"
export FACET_DATABASE="$PWD/tmp/posts.sqlite3"
export POSTS_MAIL_MODE=preview
```

Run `facet migrate` and start `./build/server` in the first terminal. In the
worker terminal, set `FACET_DATABASE` and `POSTS_MAIL_MODE` as above, and
configure delivery before starting the worker:

```sh
export POSTS_MAIL_FROM=posts@example.org
export POSTS_MAIL_PREVIEW_DIR="$PWD/tmp/welcome-mail"
./build/server worker
```

Create an account. Open the resulting `.eml` file in a mail client to view the
plain-text and HTML versions. The posts migrations already include the jobs table for SQLite and
PostgreSQL. Other Facet apps can add that table with `facet schema install jobs`.

For relay delivery, set `POSTS_MAIL_MODE=smtp`, keep `POSTS_MAIL_FROM`,
and provide the SMTP settings in the worker environment. The web process needs
only `POSTS_MAIL_MODE=smtp`.

| Setting | Value |
| --- | --- |
| `POSTS_SMTP_HOST` | Required relay hostname. |
| `POSTS_SMTP_MODE` | `starttls` by default. Use `implicit_tls` for a relay that starts with TLS. `plain` is for a literal loopback address in development or test and requires credentials and the CA setting to be unset. |
| `POSTS_SMTP_PORT` | Optional port override. The defaults are 587 for `starttls`, 465 for `implicit_tls`, and 25 for `plain`. |
| `POSTS_SMTP_USERNAME` and `POSTS_SMTP_PASSWORD` | Set both if the relay requires authentication. The app uses SMTP AUTH PLAIN over TLS. |
| `POSTS_SMTP_CA_FILE` | Optional PEM bundle for a private CA. Facet verifies the relay's hostname and certificate and uses the system trust store by default. |

In production, start the worker with `FACET_ENV=production ./build/server worker`.
Give the HTTP server and worker the same `FACET_DATABASE` and
`POSTS_MAIL_MODE` mode. Only the worker needs sender and delivery settings. They are validated when the
worker first attempts delivery, rather than at startup.
Inspect completed jobs with `./build/server jobs list` and terminal failures with
`./build/server jobs list --failed` against that database.
The worker retries failed deliveries after 10, 20, 40, and 80 seconds. Every
attempt uses the same Message-ID. A relay can accept a message just before a
connection failure, so a retry can still send a duplicate.

Stop the worker before switching the server to `POSTS_MAIL_MODE=off`.
Leave it stopped while delivery is disabled. Any queued welcome jobs remain
in the database and can be delivered when the worker runs with delivery enabled
again.
See the [jobs guide](../../docs/jobs.md) and [mail guide](../../docs/mail.md)
for worker lifecycle and relay details.

## Drafts and published posts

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

Title search ignores case for ASCII letters A–Z. Accented and other Unicode
characters match literally on both databases, so `Éclair` matches `ÉCLAIR`
and `éclair` remains a distinct spelling.

## Test the example

Run these commands from the app directory with the installed Facet CLI.

```sh
facet test
facet test test/operations/posts_test.rb
facet test test/routes/drafts_test.rb
facet test test/components/post_form_test.rb
```

The operation test calls draft creation in a native Spinel program. The route
test registers an author, creates a draft, and checks access as both the
author and a guest. Facet builds and starts the HTTP server with a disposable
SQLite database for the route test.
The component tests check the initial title and character count, then use
browser input to verify independent field counts and component instances. See [component tests](../../README.md#component-tests) to set up
the browser driver.

## Lint and format Ruby

From the app directory, run `facet lint` to check Ruby or `facet format` to
safely correct layout. Use `facet format --check` to check layout without
editing files. Both commands accept paths and use the app's RuboCop configuration
with stock rules.

When developing from a framework checkout, run `bundle install` at the checkout
root. From the app directory, use `bundle exec ../../bin/facet lint` and
`bundle exec ../../bin/facet format`.

## Seed the example and run checkout checks

Run `bundle install` from the framework checkout, put `facet` on `PATH`,
and run the commands below from `examples/posts`.
To try the workflow with sample content, create a disposable database.

```sh
facet build
demo=$(mktemp -d)
bundle exec bin/seed-demo "$demo/posts.sqlite3"
FACET_DATABASE="$demo/posts.sqlite3" ./build/server
```

The seed command creates one published post and one private draft. It prints
the demo author's email and a randomly generated password for local sign-in.
The target path must be new.

Run the additional checkout checks after building the native server:

```sh
bundle exec ruby -I../../framework -Itest -e 'Dir["test/*_test.rb"].sort.each { |file| require_relative file }'
```

The HTTP test starts the compiled server against a fresh temporary database
and drives the account and post forms without JavaScript. To also check inline
validation and focus in a browser, set up a browser driver as described in
[component tests](../../README.md#component-tests), then run:

```sh
FACET_BROWSER=chrome FACET_WEBDRIVER=/path/to/chromedriver \
  bundle exec ruby test/posts_http_test.rb -n test_browser_validation_preserves_values_and_focuses_invalid_field
```

## Run the release locally

The posts executable supports SQLite and PostgreSQL through Facet’s database adapters.
Run `facet build` from the posts app directory and deploy the generated
`build/` directory together. For SQLite, mount a persistent local volume and
set `FACET_DATABASE` to an absolute path on it. When upgrading, gracefully
stop the old server before applying migrations and starting the new release.

```sh
export FACET_DATABASE=/path/to/data-volume/posts.sqlite3
FACET_ENV=production ./build/server migrate
export FACET_BIND=127.0.0.1 FACET_PORT=3000
export FACET_ORIGIN=http://127.0.0.1:3000
FACET_ENV=production ./build/server
```

Open `http://127.0.0.1:3000/health` for a liveness check. The release logs the
status of each response and omits request targets, headers and bodies. Restart
with the same database to keep author sessions and posts.

The executable supervises four worker processes. Each connection goes to one
worker, which serves every request on it. Each worker has two handler slots
by default, and the posts app opens one database connection per slot. With
the defaults, the app opens eight database connections. A worker returns
HTTP 503 when its share of the request queue fills or a queued request expires.

| Environment variable | Default | Purpose |
| --- | --- | --- |
| `FACET_WORKERS` | 4 | Number of worker processes |
| `FACET_HANDLERS_PER_WORKER` | 2 | Maximum number of active handlers per worker |
| `FACET_QUEUE_LIMIT` | 128 | Total request queue budget divided among workers |
| `FACET_QUEUE_TIMEOUT` | 2 | Seconds a request can wait in the queue |
| `FACET_SHUTDOWN_TIMEOUT` | 15 | Seconds to let active requests finish after shutdown starts |

On SIGTERM or Ctrl-C the server stops accepting new requests and gives active
requests time to finish before it stops the workers. If a worker exits
unexpectedly, the server exits with an error so a service manager can restart it.

### SQLite connections and backups

The posts app uses `Facet::SQLite.open` for HTTP workers and migrations. Each
connection enforces foreign keys. An HTTP handler waits up to 100 ms for a
database lock and lets other requests run between retries. Initial WAL setup
retries busy errors for about five seconds.
The migrator allows up to five seconds to acquire its write transaction.

File-backed databases use WAL when the SQLite library linked into the
executable is 3.51.3 or newer. The Linux CLI bundles SQLite 3.54.1. Older
source-build SQLite libraries keep the existing journal mode. WAL lets
readers run while a writer is active. Writers still take turns. SQLite
starts an automatic checkpoint at 1,000 WAL pages.
See [SQLite's WAL documentation](https://sqlite.org/wal.html).

WAL connections default to `POSTS_SQLITE_SYNCHRONOUS=FULL`. Set
`POSTS_SQLITE_SYNCHRONOUS=NORMAL` in the environment for both commands if
your durability requirements allow losing recent commits after a power loss.
The app accepts the two uppercase values.
See [SQLite's synchronous settings](https://sqlite.org/pragma.html#pragma_synchronous).

To back up a release, gracefully stop the server and wait for its workers
to exit. Snapshot the whole data volume, including the database and any
WAL files, as one unit. Restore the snapshot to a clean volume, point
`FACET_DATABASE` to the restored database, run `./build/server migrate`,
and start the server again.

### PostgreSQL

For PostgreSQL, run `facet migrate` from the app source directory. This local
example starts a disposable Podman container with its database port bound to
loopback and a throwaway password.

```sh
podman run -d --name facet-posts-pg -p 127.0.0.1:5433:5432 \
  -e POSTGRES_PASSWORD=localtest -e POSTGRES_DB=facet_posts postgres:17
until podman exec facet-posts-pg pg_isready -U postgres; do sleep 1; done
export FACET_DATABASE="postgresql://postgres:localtest@127.0.0.1:5433/facet_posts?sslmode=disable"
facet migrate
FACET_ENV=production ./build/server
```

With an optional TLS-terminating reverse proxy such as Nginx, set `FACET_ORIGIN`
to the exact public HTTPS origin, including a nondefault port, and keep
`FACET_BIND` on the private application interface. Forward the browser's Host
and Origin to the HTTP backend. With Nginx, use
`proxy_set_header Host $http_host;` to preserve the Host header and its port.
An HTTPS public origin enables Secure on cookies. Forwarded headers cannot
select the public origin.

PostgreSQL connections default to TLS `verify-full` in both development and
production. Set `sslrootcert=/path/to/ca.crt` in the database URL to trust a
CA. The only supported `sslmode` values are `verify-full` and `disable`; the
local container example explicitly disables TLS. Use `facet migrate` from the
app source directory for PostgreSQL migrations.

Run the same HTTP workflow against each backend. The PostgreSQL tests use the
pg gem in the test process. They create and remove a separate database per
test and need a role with CREATEDB.

```sh
bundle exec ruby test/posts_http_test.rb
FACET_TEST_PG_URL="postgresql://postgres:localtest@127.0.0.1:5433/postgres?sslmode=disable" \
  bundle exec ruby test/posts_http_test.rb
FACET_TEST_PG_URL="postgresql://postgres:localtest@127.0.0.1:5433/postgres?sslmode=disable" \
  bundle exec ruby -I../../framework test/postgres_migrations_test.rb
```

When finished with the disposable test container, run `podman rm -f facet-posts-pg`.
