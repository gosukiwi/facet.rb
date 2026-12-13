# Routing and HTTP

## File router

Facet maps directories under `app/` to URLs. For example, `app/posts/[id]/page.rbx`
handles `GET /posts/42` and gives you `"42"` in `request.params["id"]`.

| File | What it does |
| --- | --- |
| `page.rbx` | Renders HTML for a GET request. |
| `layout.rbx` | Wraps pages in this directory and its subdirectories. |
| `route.rb` | Handles HTTP methods and declares route settings. |

A URL can have one handler per method. A page can share its directory with
a POST handler. For a GET that returns plain text, use a route handler
instead of a page. Save this example as `app/health/route.rb`.

```ruby
require "facet"

module HealthRoute
  def self.get(_request)
    Response.text("ok")
  end
end
```

## Requests and responses

Facet calls pages with `Page.render(request)` and route handlers with a single `Request`. It calls each enclosing layout with `Layout.render(content, request)`, from the innermost layout to the root. Pass that same request when a handler renders a layout directly or when a server component needs request data. Pages return an HTML fragment or `nil` for a 404. Handlers return a `Response`, such as HTML, text, JSON, or a redirect.

Call your application's [operations](operations.md) through `request.operations`. Choose the
request field that matches the source of the data.

| Field | GET | POST, PUT, PATCH and DELETE |
| --- | --- | --- |
| `request.params` | Path and decoded query parameters. Path values win on a name conflict. | Path parameters only. |
| `request.query_params` | All decoded query parameters, even when names match path parameters. | An empty hash. |
| `request.form` | Empty `Facet::FormData`. | Submitted fields. |

For `/posts/42?id=7`, `request.params["id"]` returns `"42"` and
`request.query_params["id"]` returns `"7"`.

`PUT` and `PATCH` require an explicit `Content-Length` and `application/x-www-form-urlencoded` `Content-Type`, even for an empty body. `DELETE` may omit both headers for an empty body. A nonempty body uses the same form rules. `GET` and empty submissions expose an empty `Facet::FormData`. All write requests require the configured `FACET_ORIGIN`.

The request also exposes `request.id` (matching the `X-Request-Id` response header), cookies, content negotiation, and sessions.

## Checked route and asset URLs

Use `Facet.path` to generate a URL. Facet checks the literal route pattern
and the keys of the literal `params:` hash at build time. You can compute the
values at runtime.

Facet converts each value to a string and encodes it as one path segment,
including any spaces or slashes. Empty segments, `.` and `..` raise
`ArgumentError`. The optional `query:` hash uses form encoding, with `+`
for spaces.

```ruby
Facet.path("/posts/[id]", params: { id: post.id }, query: { tab: "comments" })
```

The runtime `FACET_BASE_PATH` is prefixed to generated paths. At `/my-app`, `Facet.path("/")` returns `/my-app`, and a query follows that path directly. Use `Facet.asset_path("global.css")` for `/assets/global.css` and `Facet.asset_path("adapters/markdown_preview.js")` for an app adapter. Both include the runtime base path. Supply paths relative to the assets directory.

Literal URLs in markup, responses, form responses, and browser code are used as written. For client components needing URLs, generate them on the server and pass them as props or in JSON responses.

In server web RBX, use a paired `Link` for a native anchor to a checked route:

```ruby
<Link to="/posts/[id]" params={{ id: post.id }} class="post_link">
  {post.title}
</Link>
```

`to`, `params`, and optional `query` follow the same rules as `Facet.path`. Facet passes other attributes to the anchor. Omit `href` because `Link` generates it. The browser follows the link with native navigation.

This API works in server views and route handlers. Invalid or dynamic patterns, nonliteral `params:` hashes, and mismatched parameter names are build errors. Facet checks compiled server RBX and non-hidden Ruby files under the app root, including `vendor/`. It skips the root `test/`, `node_modules/`, and generated build directories. Ruby files reached through symbolic links are not scanned.

## Page metadata

A server page can declare metadata with `<Metadata />` inside its rendered RBX. The tag contributes data to the layout and emits no HTML. Props become string keys. Multiple declarations merge in render order, with later values taking precedence for the same key.

A layout opts in by defining `self.render` directly with an optional `metadata:` keyword. Nested layouts receive the same hash. Pages without metadata use each layout's keyword default. Layouts choose how to render metadata. Route handlers that call a layout directly can pass the keyword themselves.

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

## Not-found and error views

### Not-found view

An optional root `app/not-found.rbx` defines a named module with a zero-argument `self.render`. Facet renders it inside the root layout, when present, with status 404 for unmatched routes and pages that return `nil`. The root layout receives the request in each case. A handler can return `request.not_found` and chain response methods such as `.no_store`. Requests accepting JSON and apps without the view receive the plain-text `Not found` 404. When the view is configured, both representations include `Vary: Accept` so caches distinguish them. Explicit responses and missing assets keep their own behavior.

### Error view

An optional root `app/error.rbx` defines a named module with a zero-argument `self.render` that returns a complete HTML document. Facet renders it with status 500 when a request raises an unexpected exception, without applying any layout. Requests accepting JSON, apps without the view, and failures while rendering the view receive the plain-text `Internal server error` response. Facet reports the original exception and keeps it out of the view. Explicit responses and HTTP protocol errors keep their own behavior.

## Route settings and constraints

Declare route-wide policies in a named route module with a literal `SETTINGS` hash, even when that module has no handlers:

```ruby
module PrivateRoute
  SETTINGS = {cache_control: "no-store"}
end
```

Each setting applies to the page and handlers in its directory and to child routes. Omit a key to inherit the nearest parent value. Set it to `nil` to clear that value.

An explicit response header takes precedence over a route setting, which takes precedence over framework-generated fallback headers. A matched page returning `nil` applies its settings to the generated 404. An unmatched path has no route settings. Invalid `SETTINGS` declarations fail the build.

### Parameter constraints

Dynamic segments can be constrained using literal regular expressions in route settings:

```ruby
module PostRoute
  SETTINGS = {constraints: {id: /[1-9][0-9]{0,17}/}}
end
```

A constraint must match the entire decoded segment. Facet keeps captured
parameters as strings. If a constraint fails, Facet tries the next route.
If none match, it returns 404.

- Use each parameter name once as a symbol. Supply a literal regular expression or `nil`.
- Child routes inherit each rule independently. Set a name to `nil` to clear its rule, or set `constraints: nil` to clear them all.
- Segments use UTF-8. Facet rejects the `/e`, `/s` and `/n` encoding modifiers.
- Named recursion works. Facet reserves `\g<0>` and `\g'0'` for whole-expression recursion and rejects them even in character classes and extended-mode comments.

## Route middleware

Use a route module to run middleware before a matched page or handler:

```ruby
module AccountRoute
  SETTINGS = {middleware: {require_sign_in: :all}}

  def self.require_sign_in(request)
    return nil if request.session["user_id"]

    Response.redirect("/sign-in").no_store
  end
end
```

Each name refers to a public `self` method in the declaring module. Select `:get`, `:post`, `:put`, `:patch`, `:delete`, or `:all`. Middleware receives the same request as the route. Return `nil` to continue or a `Response` to stop. Returning any other value raises an error. Sessions and route cache settings also apply to an early response, and an explicit `Cache-Control` header wins.

Middleware runs from root to child, in declaration order within each directory. Use `skip_middleware: [:name]` to remove an inherited name for a directory and its descendants, and optionally redeclare it locally. Duplicate active names and unknown removals fail the build. Sibling directories remain independent. Middleware runs only for matched routes, after request validation, and does not run for assets or unmatched paths.
