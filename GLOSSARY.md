# Facet.rb

Core domain language for the Facet.rb web framework, covering routing, server and browser views, persistence, background jobs, and the CLI.

## Language

### Views and browser

**RBX**:
Ruby source with embedded markup that compiles into Ruby code returning HTML.

**Page**:
A `page.rbx` view that supplies the GET response at its directory's route.

**Page metadata**:
App-owned, string-keyed data returned with a **Page** and passed to **Layouts** that opt in.

**Not-found view**:
The optional root `app/not-found.rbx` view rendered for app-wide HTML 404 responses.

**Error view**:
The optional standalone root `app/error.rbx` view rendered for unexpected HTML 500 responses.

**Layout**:
A `layout.rbx` view that wraps **Pages** in its route subtree.

**Mail view**:
An **RBX** template rendered on the server to supply the HTML body of an email.

**Local function component**:
An **RBX** tag such as `<.UserAvatar />` that calls a helper on the current receiver with keyword props.

**Client component**:
A class declared in a `.client.rbx` file that renders initial HTML on the server and handles browser events through compiled WebAssembly, with isolated Ruby state per mounted instance.

**Browser runtime**:
The JavaScript bridge loaded by `<FacetRuntime />` that connects mounted **Client components** to their WebAssembly instances and the DOM.

**Enhanced form**:
A native form in a **Client component** whose submission is sent by the browser bridge and whose response is delivered to a named Ruby method.

**Component request**:
A same-origin HTTP request sent by a mounted **Client component**, with the response delivered to a named Ruby method.

**Request slot**:
A place for one active **Component request**, scoped to a mounted **Client component** and HTTP method, named or unnamed.

**Element ref**:
A name for an HTML element within one mounted instance of a **Client component**.

**JS interop**:
A mounted **Client component** calling browser or imported JavaScript modules, holding handles to JS objects, and receiving results or callbacks in Ruby.

**JavaScript adapter**:
An app-owned integration that lets a **Client component** delegate a DOM subtree to a JavaScript library.

**JavaScript pin**:
An app's association between an import name and an exact version of a browser JavaScript dependency.

### Routing and HTTP

**Route handler**:
A GET, POST, PUT, PATCH, or DELETE method in a `route.rb` module that returns a `Response`.

**Base path**:
The configured URL prefix at which an app is mounted, used for route lookup, generated route and asset URLs, and **Session** cookie scope.

**Route pattern**:
A literal URL shape, such as `/posts/[id]`, used to identify a route and its **Dynamic segments**.

**Route link**:
A server **RBX** `Link` that renders a native anchor to a build-checked **Route pattern**.

**Route setting**:
A policy declared for a route directory and inherited by its descendants, where the nearest declaration supplies a value or clears it.

**Route middleware**:
An app-defined step that can act on a matched request before the **Page** or **Route handler**, declared for a route directory and its descendants.

**Route parameter constraint**:
An inherited regular expression that must match the entire decoded value of a named **Dynamic segment** for a route to match.

**Dynamic segment**:
A route directory, such as `[id]`, that captures part of the URL in the route parameters.

**Rate-limit policy**:
A rule that sets how many requests can proceed for each app-defined key during a time window.

**Rate-limit store**:
The app-supplied backend that tracks usage of a **Rate-limit policy** across HTTP workers.

### Application, data, and sessions

**Services**:
The dependencies assembled for an **Operations** object: its database connection and optional **Background jobs**, **Memory cache**, and mailer.

**Operations**:
The app-defined object returned by `Application.operations` and passed into **Pages** and **Route handlers**.

**Memory cache**:
An app-owned, per-process store for temporary values used by **Operations**.

**Session**:
Server-side state associated with a client across HTTP requests.

**Session store**:
The app-supplied backend that persists **Sessions**.

**OAuth attempt**:
A pending authorization request for one provider in a **Session**. A new attempt for the same provider replaces the previous one.

**Flash notice**:
A single **Session** message shown once at its exact destination after a successful render.

**Migration**:
An app-owned, numbered SQL pair (`NNN_name.up.sql` and optional `NNN_name.down.sql`) for the app's database engine.

### Background jobs

**Background job**:
A request to run an **Operations** task independently of an HTTP request, at or after its scheduled time.

**Background worker**:
A process that runs available **Background jobs**.

**Job attempt**:
One try by a **Background worker** to run a **Background job**.

### Tooling and testing

**Runtime**:
The Spinel package named `facet` that provides core types such as `Request` and `Response` to compiled applications.

**CLI**:
The `facet` executable that creates **Starter apps** and builds, tests, serves during development, and migrates the app in the current directory.

**Starter app**:
An app generated by `facet new`, with a notes example and a choice of database.

**Operation test**:
An app test that calls an **Operations** method directly in a native Spinel program.

**Route test**:
An app test that makes HTTP requests to the compiled app.

**Isolated test server**:
A block-scoped server process with a fresh migrated database and app configuration for a **Route test**.

**Browser session**:
An HTTP client with its own cookies in a **Route test**.

See the [consumer guide](docs/guide/README.md) for app usage and [framework internals](docs/internals/README.md) for contributor documentation.
