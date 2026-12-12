# Background jobs

Facet stores background jobs in the app's SQLite or PostgreSQL database. An
HTTP operation can commit a job with its own writes. A separate process runs
the job when it becomes available, even if the HTTP server has restarted.

## Set up the app

Install the jobs migration using the app's resolved Facet package. The command
infers the database engine from `FACET_DATABASE` (PostgreSQL for
`postgresql://` or `postgres://`, otherwise SQLite), chooses the next migration
version, and generates `migrations/NNN_background_jobs.up.sql` and
`migrations/NNN_background_jobs.down.sql` for that engine. It is safe to run
again.

```sh
facet schema install jobs
```

Build and migrate before starting the server or worker. For SQLite, run
`facet migrate` from the app or `./build/server migrate` from the deployed
release. For PostgreSQL, run `facet migrate` from the source app with the
PostgreSQL URL in `FACET_DATABASE`.

Define the registry in `application.rb`. Each name is a stable string and each
lambda receives the app's operations and a hash of arguments. The lambda
calls an ordinary operation.

```ruby
require "facet/jobs"
require_relative "operations/reports"

Application = Facet::Application.new(
  jobs: {"reports.generate" => ->(operations, args) { operations.generate(args.fetch("report_id")) }},
  operations: ->(services) { ReportOperations.new(services.database, services.jobs) }
)
```

The default database setup opens a fresh connection to the database selected by
`FACET_DATABASE`. An optional `database:` factory can supply an app adapter. The worker uses it to claim, renew,
and finish jobs. The adapter provides `execute(sql, parameters)` with
numbered placeholders such as `$1` and returns rows as arrays. The worker also
builds operations with a separate connection and initializes their other
dependencies. The database factory receives the build directory and any app
arguments after `worker`. Job inspection and
pruning only open the database connection.

## Enqueue in an operation

Facet passes a queue using the same connection as the operation’s database
transaction. The example assumes the app adapter provides `transaction`
and returns the result of the block. If the transaction rolls back, both
writes roll back.

```ruby
class ReportOperations
  def initialize(database, jobs)
    @database = database
    @jobs = jobs
  end

  def request_report(report_id)
    @database.transaction do
      @database.execute("INSERT INTO reports (id) VALUES ($1)", [report_id])
      @jobs.enqueue("reports.generate", {"report_id" => report_id})
    end
  end
end
```

`enqueue` returns an integer job ID. Its arguments must be a JSON object,
with string keys at every depth and values that can be represented in JSON.
Pass `available_at: Time.now + 300` to make the job eligible in five minutes.
Omitting `available_at` uses `Time.now`. Store durable identifiers in job
arguments so the handler can load the current state when it runs.

## Run and deploy workers

Start the worker separately from the HTTP server using the same build and
database configuration.

```sh
FACET_ENV=production ./build/server worker
```

Each worker runs one job at a time. Run additional worker processes when you
need more concurrency. Ordinary polling and lease renewals are quiet. Use
[structured reporting](reporting.md#background-jobs) or the completed job
history below when investigating failures. Worker processes accept these
settings in seconds.

| Setting | Default | Effect |
| --- | --- | --- |
| `FACET_JOBS_POLL_SECONDS` | 1 | Time to wait before looking again when no job is ready. |
| `FACET_JOBS_LEASE_SECONDS` | 60 | Time a worker can hold a claim without renewing it. |
| `FACET_JOBS_RENEW_SECONDS` | 15 | Time between renewals. Use a value shorter than the lease. |

Each failed attempt consumes one of five attempts. Facet waits 10, 20, 40, and
80 seconds before successive retries. When a worker dies, another worker
recovers the job after its lease expires and applies the same delay. An
unknown job name or unreadable argument object fails immediately. Keep
clocks synchronized across hosts because workers use their own clocks for
lease timestamps. On SIGTERM or SIGINT, a worker stops claiming new jobs and
lets its current attempt finish. A forced exit leaves the job for lease
recovery.

Delivery is at least once. Lease expiry cannot stop a handler that's already
running. A native call that blocks the scheduler can delay lease renewal,
and side effects from the earlier attempt can overlap a retry. Make the
operation idempotent so running it again after a crash or expired lease is safe.
For example, store a unique report ID with the generated result and update it
atomically.

Deploy workers that understand a new job name or argument shape before
deploying servers that enqueue it. Keep support for earlier names and
arguments until the queued jobs that use them have drained.

## Inspect and prune completed jobs

Run these commands with the same database configuration as the worker.

```sh
./build/server jobs list
./build/server jobs list --failed
./build/server jobs prune
```

`list` returns a JSON array of up to 50 recent completed jobs. Use `--failed`
to show only terminal failures. A handler exception is recorded by class in a
short summary. Exception messages and job arguments are excluded from the
history output. Facet clears the stored argument payload when a job succeeds
or reaches terminal failure.

`prune` deletes old completed rows in batches and returns a JSON count.
It keeps successes for 24 hours and terminal failures for seven days by
default. Set `job_retention: { succeeded: 86_400, failed: 604_800 }` on the
application to change either retention period in seconds. Run
`./build/server jobs prune` hourly from an external scheduler with the app's
database configuration.
