# Cache

Use an [in-memory store](#in-memory-store) for data that one process can
reuse. Choose the [SQL store](#sql-store) when workers need to share entries
or see each other's deletions.

This operation caches recent posts for a minute. Check for `nil` because
`false` is a valid cached value.

```ruby
value = @cache.read("posts:recent")
if value.nil?
  value = recent_posts_data
  @cache.write("posts:recent", value, expires_in: 60)
end
```

After publishing a post, call `@cache.delete("posts:recent")` to refresh the list on the next read.

## Keys, values and expiration

- Use a nonempty UTF-8 key of at most 1,024 bytes with no NUL bytes.
- Supply a positive, finite number of seconds for `expires_in`.
- Store strings, finite numbers, booleans, arrays or hashes with string keys. Arrays and hashes can contain `nil`. Facet reserves a top-level `nil` for missing and expired entries.
- The cache serializes values as JSON and returns independent copies. A delete tells you whether it removed a live entry.

Invalid keys, values, lifetimes and limits raise `ArgumentError`.

Neither store locks the work between a miss and a write. Concurrent misses can
therefore calculate the same value more than once.

## In-memory store

Set `cache: :memory` to share one store across the process's handler slots:

```ruby
Application = Facet::Application.new(
  cache: :memory,
  operations: ->(services) { Operations.new(cache: services.cache) }
)
```

For custom limits, create a `Facet::Cache::MemoryStore` and pass it as `cache:`.

By default, the store holds up to 1,000 entries, 16 MiB of key plus encoded
value bytes, and 256 KiB per encoded value. Override these with `max_entries:`,
`max_bytes:`, and `max_value_bytes:` when creating the store. When space runs low, Facet removes expired entries first, then the least
recently used live entries. `write` returns `false` when an encoded value or its
key plus value cannot fit, and leaves any previous entry for that key intact.

Each store is local to one process, so workers do not share cache entries or
invalidation. A development server restart clears its cache. The store locks
individual reads, writes, and deletes.

## SQL store

The SQL store shares entries and invalidation between processes using the same
SQLite or PostgreSQL database. Install its migration from the app directory:

```sh
facet schema install cache
```

Facet reads `FACET_DATABASE` to select PostgreSQL for a `postgresql://` or
`postgres://` URL and SQLite otherwise. The command generates the next
numbered pair of `facet_cache` migrations. You can run it again safely.

For the app database, run `facet build && facet migrate` before startup.
For a separate cache database, apply only the cache migration there.
See [Migrations](data-and-migrations.md#migrations) for deployed releases.

Set `cache: :sql` to create a store on each slot or worker's database
connection. Facet infers the dialect from a supported SQLite or PostgreSQL
connection and reports a missing or unsupported database.

```ruby
Application = Facet::Application.new(
  cache: :sql,
  operations: ->(services) { Operations.new(cache: services.cache) }
)
```

The store uses the connection's current transaction. Database errors propagate
to the caller. For a separate database or custom limits, construct a standalone
`Facet::Cache::SQLStore` with a connection and `dialect: :sqlite` or
`:postgresql`. An object passed as `cache:` is shared unchanged across handler
slots. To use the slot-bound connection, construct the standalone store inside
`operations:` from `services.database` for each slot instead.

The SQL store has the same key, value, TTL, read, delete, and validation rules
as the in-memory store. Its encoded value limit defaults to 256 KiB and can be
changed with `max_value_bytes:`. An oversized write returns `false` and leaves
the previous entry intact. It has no aggregate entry or byte cap and does not
evict live entries. Expiration uses the database clock: SQLite uses the host
clock shared by local processes, while PostgreSQL uses the server clock.

Expired entries remain in the database until overwritten or pruned. Call
`cache.prune(limit: 1000)` from an app operation on a schedule suited to the
app. It deletes at most the specified number of expired entries and returns
the number deleted. The default limit is 1,000. Errors propagate to the caller.
