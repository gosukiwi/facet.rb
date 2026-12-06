# Facet.rb glossary

| Term | Meaning in Facet |
| --- | --- |
| RBX | Ruby source with embedded markup. Facet compiles RBX expressions into Ruby that renders HTML. |
| Page | A `page.rbx` view that supplies the GET response at its directory's route. |
| Page metadata | App-owned, string-keyed data returned with a page and passed to layouts that opt in. |
| Not-found view | The optional root `app/not-found.rbx` view rendered for app-wide HTML 404 responses. |
| Error view | The optional standalone root `app/error.rbx` view rendered for unexpected HTML 500 responses. |
| Layout | A `layout.rbx` view that wraps pages in its route subtree. |
| Mail view | An **RBX** template rendered on the server to supply the HTML body of an email. |
| Route handler | A GET, POST, PUT, PATCH, or DELETE method in a `route.rb` module. It returns a `Response`. |
| Base path | The configured URL prefix at which an app is mounted, used for route lookup, generated route and asset URLs, and Facet session cookie scope. |
| Route pattern | A literal URL shape, such as `/posts/[id]`, used to identify a route and its dynamic segments. |
| Route link | A server RBX `Link` that renders a native anchor to a build-checked route pattern. |
| Route setting | A policy declared for a route directory and inherited by its descendants. For each setting, the nearest declaration supplies a value or clears it. |
| Route middleware | An app-defined step that can act on a matched request before the **Page** or **Route handler**. A route directory can declare it for itself and its descendants. |
| Rate-limit policy | A rule that sets how many requests can proceed for each app-defined key during a time window. |
| Rate-limit store | The app-supplied backend that tracks usage of a **rate-limit policy** across HTTP workers. |
| Route parameter constraint | An inherited regular expression that must match the entire decoded value of a named dynamic segment for a route to match. |
| Dynamic segment | A directory such as `[id]` that captures part of the URL in the route parameters. |
| Client component | A class declared in a `.client.rbx` file. It renders initial HTML on the server and handles browser events through compiled WebAssembly. Each mounted instance has its own Ruby state. |
| Enhanced form | A native form in a client component whose submission is sent by the browser bridge and whose response is delivered to a named Ruby method. |
| Component request | A mounted client component sending a same-origin HTTP request with the response delivered to a named Ruby method. |
| Request slot | A place for one active component request, scoped to a mounted client component and HTTP method, named or unnamed. |
| JavaScript adapter | An app-owned integration that lets a client component use a JavaScript library for part of its interface. |
| JavaScript pin | An app's association between an import name and an exact version of a browser JavaScript dependency. |
| Element ref | A name for an HTML element within one mounted instance of a **client component**. |
| Operations | The app-defined object returned by `Application.operations` and passed into pages and handlers. The app chooses its structure. |
| Background job | A request to run an app operation independently of an HTTP request, at or after its scheduled time. |
| Background worker | A process that runs available **background jobs**. |
| Job attempt | One try by a **background worker** to run a **background job**. A job may have multiple attempts before it finishes. |
| Memory cache | An app-owned, per-process store for temporary values used by operations. |
| Runtime | The Spinel package named `facet` that provides types such as `Request` and `Response` to compiled applications. |
| CLI | The `facet` executable that builds, tests, serves during development, and migrates the app in the current directory. |
| Operation test | An app test that calls an operation directly in a native Spinel program. |
| Route test | An app test that makes HTTP requests to the compiled app. |
| **Session** | Server-side state associated with a client across requests. |
| **Session store** | The app-supplied backend that persists **Sessions**. |
| Flash notice | A single session message shown once at its exact destination after a successful render. |
| Browser session | An HTTP client with its own cookies in a route test. |
| Migration | An app-owned, numbered SQL file. The compiled release includes its SQLite migrations and commits each version with its SQL. |

See the [framework README](README.md) for setup and usage.
