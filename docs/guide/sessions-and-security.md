# Sessions, flash, cookies, and rate limits

## Cookies and origins

`request.cookie("name")` reads the unescaped cookie value for this request. Missing and repeated names return an empty string.

Attach a single `Set-Cookie` header with:

```ruby
Response.redirect("/account").with_cookie("name=value; Path=/; HttpOnly; SameSite=Lax")
```

Applications set cookie attributes and validate the token before resolving identity. The HTTP adapter checks `Host` and requires the configured public `FACET_ORIGIN` on every `POST`, `PUT`, `PATCH`, and `DELETE`, including sign-in and sign-out. In production, an HTTPS public origin adds `Secure` to response cookies even when the proxy reaches the app over HTTP.

## Sessions

To keep a user signed in across requests, run `facet schema install sessions`,
then `facet build && facet migrate`. Set `session:` to a positive lifetime
in seconds. This example stores sessions for 14 days using the handler
slot's database connection.

```ruby
Application = Facet::Application.new(
  operations: ->(services) { AppOperations.new(services.database) },
  session: 14 * 24 * 60 * 60
)
```

A custom callable can return a `Facet::SessionConfig` with another durable store. It receives the slot's services object. Workers build only operations.

Use `request.session` in a handler, page or layout. After sign-in, rotate
the token before you set the user's identity.

```ruby
request.session.regenerate
request.session["user_id"] = user_id
```

| Method | Effect |
| --- | --- |
| `session["key"]` and `session["key"] = value` | Read and write a value. |
| `session.fetch("key")` | Raise `KeyError` for a missing key. Pass a default value or a block to handle missing keys. Stored `nil` and `false` remain unchanged. |
| `session.delete("key")` | Remove one value. |
| `session.regenerate` | Clear the data and rotate the token. |
| `session.destroy` | Revoke the session and clear the cookie. |

Keys are strings and values must be supported by the store's serialization. Facet reserves the `session` cookie for these operations and scopes it to `FACET_BASE_PATH`.

Facet saves changes once after the handler returns or the page and layouts finish rendering. This includes redirects and generated 404 responses. Reads leave the store unchanged. Expiry is fixed when Facet creates the session. A handler's own writes may persist even if the subsequent session save fails.

### Custom session store contract

Digests are SHA-256 hashes of opaque cookie tokens. Stores must be shared by all workers and survive restarts. The posts example stores session data as JSON in SQLite or PostgreSQL.

Implement the first four methods for every store. Flash and [OAuth](oauth.md) also require `delete_value_if_active`.

- `load(digest)` returns `nil` or a hash with `"data"` (a hash) and `"expires_at"` (an integer timestamp).
- `replace(old_digest, new_digest, data, expires_at)` atomically deletes the old record, if present, and inserts the new one.
- `update_if_active(digest, changes, now)` applies the supplied string-keyed changes to an existing unexpired record and preserves its expiry. An entry is `[true, value]` to set a key or `[false, nil]` to delete it. Updates must merge independent changes and never recreate a revoked or expired record.
- `delete(digest)` revokes the session.
- `delete_value_if_active(digest, key, expected, now)` (for flash and OAuth) atomically removes the key only if its value equals `expected` and the record is unexpired. Return `true` when removed and `false` otherwise. Preserve other keys and expiry.

## Flash messages

Assign a value before returning a form redirect:

```ruby
request.flash[:notice] = "Draft created."
Facet::FormResponse.redirect(request, post_path).no_store
```

Flash accepts string or symbol keys and JSON-compatible values, including `nil` and `false`. The returned form redirect queues all the assigned values for its destination and replaces any pending flash in the session. Use a same-origin path starting with a single slash. Facet matches the path the browser requests, including its normalization of dot segments. Query strings and fragments do not affect the match. Destinations outside the configured mount are not queued.

Read flash during rendering on a `GET` to the destination. Pages and their layouts get this behavior automatically. In a route handler, do any lookups or writes first and wrap the view in `request.render`:

```ruby
# Look up post and owner before rendering.
request.render do
  notice = request.flash.fetch(:notice, nil)
  Response.html(PostDetail.render(
    post: post, owner: owner, error: "", title: post.title, body: post.body, notice: notice
  ))
end
```

`request.flash[:notice]` returns `nil` for a missing key. Use `fetch` for a default or a fallback block, or to raise `KeyError` when a required key is missing. Reads outside rendering return missing values. Assignments queue values for the next request, so the request that assigns them cannot read them back.

The same flash values are available throughout a render. Facet claims the whole flash after saving the session if the render read a pending key and the handler returns its successful response with a body. Discarded responses, responses without a body, and exceptions leave flash pending. Other paths and sessions leave it pending as well.

Keep render blocks that read flash limited to rendering. Facet may call the block a second time without flash if another request claimed it first or if the first render returns an error response with a body.

## Rate limits

Run `facet schema install rate-limits`, then build and migrate the app. Set `rate_limit_store: :sql` to use the handler slot's database connection. A custom callable receives the same services object used for the slot's operations. Background workers build operations without a rate limit store.

```ruby
Application = Facet::Application.new(
  operations: ->(services) { AppOperations.new(services.database) },
  rate_limit_store: :sql
)

# In a route module with SETTINGS = { middleware: { throttle: :post } }
LOGIN_LIMIT = Facet::RateLimit.new(
  "login",
  limit: 10,
  window: 60,
  key: ->(request) { request.params.fetch("account") }
)

def self.throttle(request)
  LOGIN_LIMIT.call(request)
end
```

Each policy has a stable nonempty string name, a positive integer count and window in seconds, and a callable that derives the app's key from the request.

A custom store implements `consume(name, key, limit, window)` and must atomically check and consume a permit across all connections and workers. Return `nil` for an allowed request, or the positive integer seconds remaining, rounded up, for a denied request. A denial returns plain HTTP 429 with `Retry-After` and `Cache-Control: no-store`. Store errors follow normal request error handling.
