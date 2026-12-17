# Facet.rb glossary

Use the [guides](docs/guide/README.md) for examples and the
[framework internals](docs/internals/README.md) for implementation details.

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

**Component children**:
The content between opening and closing **RBX** component tags, passed to the component as the `children:` prop. A **Client component** receives children from a server view as a rendered HTML fragment.

**Sibling key**:
A `key` on an **RBX** HTML or component tag that identifies a direct sibling across renders, preserving its DOM node and client component state when siblings reorder, and replacing the subtree when the key changes.

**Render scope**:
The render context of a server view, mail view, component, local component, keyed HTML element, keyed component or local tag, or client component root. It decides the **Scoped IDs** generated inside that render.

**Scoped ID**:
An opaque string identifier for a name in the current **Render scope**, used by symbol IDs and ID references in **RBX** markup and returned by `uid`.

**Portal**:
An **RBX** entry in a **Client component** that renders its content under a **Portal target** outside the component’s normal DOM position while keeping the owning component’s state, handlers, refs, and lifecycle behavior.

**Portal target**:
The document element where a **Portal** renders its content. It is chosen by the portal’s `to` value, or the document body by default.

**Client component**:
A class declared in a `.client.rbx` file that renders initial HTML on the server and handles browser events through compiled WebAssembly, with isolated Ruby state per mounted instance.

**Browser runtime**:
The JavaScript bridge loaded by `<FacetRuntime />` that connects mounted **Client components** to their WebAssembly instances and the DOM.

**Enhanced form**:
A native form in a **Client component** whose submission is sent by the browser bridge and whose response is delivered to a named Ruby method.

**Component request**:
A same-origin HTTP request sent by a mounted **Client component**, with the response delivered to a named Ruby method.

**Request slot**:
A named or unnamed slot that holds one active **Component request** for a mounted **Client component** and HTTP method.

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
The database connection and optional job queue, cache and mailer available to **Operations**.

**Operation**:
A Ruby method that performs an app task, such as creating a note.

**Operations**:
The object your `operations:` lambda returns. Pages and route handlers access it through `request.operations`. Background jobs receive the worker's own object.

**Repository**:
A Ruby class in your app that reads and writes data for **Operations**.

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
The `facet` command. Use it to create a **Starter app**, run a development server, test and build an app, or apply migrations.

**Starter app**:
An app generated by `facet new`, with a notes example and a choice of database.

**Operation test**:
An app test that calls an **Operations** method directly in a native Spinel program.

**Route test**:
An app test that makes HTTP requests to the compiled app.

**Isolated test server**:
A server process that runs for one test block with its own settings and a fresh database with migrations applied.

**Browser session**:
An HTTP client with its own cookies in a **Route test**.
