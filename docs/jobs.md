# Background jobs

Facet stores background jobs in the app's SQLite or PostgreSQL database. An
HTTP operation can commit a job with its own writes. A separate process runs
the job when it becomes available, even if the HTTP server has restarted.

## Set up the app

Copy the SQLite schema into the app's migrations using the next free version.
For PostgreSQL, also copy the PostgreSQL schema into the override directory
with the same filename.

```sh
runtime="$(facet runtime-path)"
mkdir -p migrations
cp "$runtime/facet/jobs/schema/sqlite.sql" migrations/005_background_jobs.sql

# Add this override if the app runs on PostgreSQL.
mkdir -p migrations/postgresql
cp "$runtime/facet/jobs/schema/postgresql.sql" migrations/postgresql/005_background_jobs.sql
```

Build and migrate before starting the server or worker. For SQLite, run
`facet migrate` from the app or `./build/server migrate` from the deployed
release. For PostgreSQL, run `facet migrate` from the source app with the
PostgreSQL URL in `FACET_DATABASE` or as the command's database argument.

Define the registry in `application.rb`. Each name is a stable string and each
lambda receives the app's operations and a hash of arguments. The lambda
calls an ordinary operation.

```ruby
require "facet/jobs"
require_relative "infrastructure/database"
require_relative "operations/reports"

module Application
  def self.database(_build, _args)
    Infrastructure::Database.open(ENV.fetch("FACET_DATABASE"))
  end

  def self.operations(build, args)
    ReportOperations.new(database(build, args))
  end

  def self.jobs
    {"reports.generate" => ->(operations, args) { operations.generate(args.fetch("report_id")) }}
  end
end
```

`Application.database(build, args)` opens a fresh app adapter or connection
to the same database used by the app. The worker uses it to claim, renew,
and finish jobs. The adapter provides `execute(sql, parameters)` with
numbered placeholders such as `$1` and returns rows as arrays. The worker also
calls `Application.operations(build, args)` to open a separate app connection
and initialize the operation's other dependencies. Both methods receive the
build directory and any app arguments after `worker`. Job inspection and
pruning only open the database connection.

## Enqueue in an operation

Create a queue with the connection used by the operation's database
transaction. The example assumes the app adapter provides `transaction`
and returns the result of the block. If the transaction rolls back, both
writes roll back.

```ruby
class ReportOperations
  def initialize(database)
    @database = database
    @jobs = Facet::Jobs::Queue.new(database, Application.jobs)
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
the completed job history below when investigating failures. Worker processes
accept these settings in seconds.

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
or reaches terminal failure. Structured worker reporting is tracked
separately in [issue #75](https://github.com/gosukiwi/facet.rb/issues/75).

`prune` deletes old completed rows in batches and returns a JSON count.
It keeps successes for 24 hours and terminal failures for seven days by
default. To change retention, set `FACET_JOBS_SUCCESS_RETENTION_SECONDS`
and `FACET_JOBS_FAILURE_RETENTION_SECONDS` when running the command. Run
`./build/server jobs prune` hourly from an external scheduler with the app's
database configuration.
