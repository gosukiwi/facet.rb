# Reporting

Facet writes newline-delimited JSON events to stdout. The default minimum level
is `info`. Supported levels, in order, are `debug`, `info`, `warn`, and `error`.
Capture stdout from the HTTP server and background workers with your deployment's
log collector. Start with 14 days of retention and adjust it to your needs.

Pass a `reporting:` callable in `application.rb` to return a
`Facet::Reporting::Config` for both processes. Return `nil` to use the defaults.
This example uses an app-owned `ErrorTracker`.

```ruby
Application = Facet::Application.new(
  operations: ->(services) { AppOperations.new(services.database) },
  reporting: -> { Facet::Reporting::Config.new(
      level: :info,
      query: {"/posts" => ["page"], "/posts/[id]" => ["tab"]},
      reporter: ->(exception, context) { ErrorTracker.capture(exception, context) }
    ) }
)
```

## HTTP requests

A `request` event records the generated `request_id`, HTTP `method`, `route`,
response `status`, and elapsed `duration_ms`. Facet returns that same ID in the
`X-Request-Id` response header and exposes it as `request.id` to route handlers
that accept a `Request` argument. Use the ID to find the corresponding log event.
Request completions are logged at `info`, and uncaught handler exceptions are
logged at `error` with their `exception_class`.

Request duration runs from receipt of the complete request to when Facet has a
response ready. It includes time waiting for a handler slot and ends before
HTTP serialization, network writes, and the error reporter callback.

Matched routes use directory templates such as `/posts/[id]`. Other requests
use the labels `asset`, `unmatched`, or `rejected`. Query logging is opt-in per
route template. In the configuration, map each route template string to an array
of exact query key strings. The logged `query` object contains allowlisted
decoded keys with bounded values. Repeated keys have array values. Allowlist
only fields that are safe to store in your logs.

## Background jobs

A `job` event records `job_id`, `job_name`, `attempt`, `outcome`, and
`duration_ms`. The ID stays the same across attempts.

| Outcome | Level | When it is recorded |
| --- | --- | --- |
| `succeeded` | `debug` | A worker finishes the job successfully. |
| `retry` | `warn` | A failed or expired attempt is scheduled to run again. |
| `failed` | `error` | A job reaches terminal failure. |

Each event follows a committed queue transition. Lease recovery records
`duration_ms` as JSON `null` because the recovering worker cannot measure the
attempt's duration. Failures include `exception_class` for a handler exception
or a fixed `failure_reason` such as `unknown_handler`, `invalid_arguments`, or
`lease_expired`. Empty polls and successful renewals produce no events. A fatal
worker infrastructure exception emits an `error`-level `worker_error` event
with `phase` (`startup` or `run`) and `exception_class` before the process exits.

## Error reporter

The optional reporter receives the original exception and a context hash
with string keys, including `event` and the safe request, job, or worker
metadata. A terminal job failure with a fixed reason passes `nil` as the
exception. Facet invokes the reporter for uncaught HTTP exceptions,
terminal job failures, and fatal worker exceptions, independently of the
stdout level filter. If the callback raises a `StandardError` or `ScriptError`,
Facet emits a `reporter_failed` event and preserves the application's response,
queue transition, or exit.

Default logs and reporter context omit cookies, request bodies, job arguments,
and exception messages. The original exception passed to the callback may
contain sensitive information. Review what your error tracker exports.
