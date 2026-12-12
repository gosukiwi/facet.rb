# Cache

Apps can pass a cache store to their operations. An operation can read,
calculate, and write a value, and another operation can explicitly invalidate it:

```ruby
value = @cache.read("posts:recent")
if value.nil?
  value = recent_posts_data
  @cache.write("posts:recent", value, expires_in: 60)
end

@cache.delete("posts:recent")
```

`expires_in` is required and is a positive, finite number of seconds. A read
returns `nil` on a miss or expiration; check for `nil` so a cached `false` is
not mistaken for a miss. A delete returns whether it removed a live entry. The
cache serializes values as JSON and returns independent copies. Top-level `nil`
is reserved for misses. Values can be strings, finite numbers, booleans,
arrays, and hashes with string keys; arrays and hashes can contain `nil`.
Keys are nonempty UTF-8 strings of at most 1024 bytes with no NUL bytes.
Invalid keys, values, TTLs, and limits raise `ArgumentError`.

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
`max_bytes:`, and `max_value_bytes:` when creating the store. Expired entries
are reclaimed when space is needed; the least recently used live entries are
then evicted as needed. `write` returns `false` when an encoded value or its
key plus value cannot fit, and leaves any previous entry for that key intact.

Each store is local to one process, so workers do not share cache entries or
invalidation. A development server restart clears its cache. The store locks
individual reads, writes, and deletes.

## SQL store

The SQL store shares entries and invalidation between processes using the same
SQLite or PostgreSQL database. Install its SQLite migration and PostgreSQL
override from the app directory:

```sh
facet schema install cache
```

The command chooses the next migration version and generates
`migrations/NNN_facet_cache.sql` and the matching file in
`migrations/postgresql/`. It is safe to run again. Build and migrate as usual
before starting the app. SQLite migrations are included in the release; run
`facet migrate` from the app or `./build/server migrate` from the deployed
release. For PostgreSQL, run `facet migrate` from the source app with the
database URL in `FACET_DATABASE` or as the command's database argument.
For either dialect, the environment variable takes precedence over the argument.
If the cache uses a separate database, apply only the matching generated cache
migration there with your chosen migration tooling; do not apply the primary
app's schema to that database.

Set `cache: :sql` to create a store on each slot or worker's database
connection. Facet infers the dialect from a supported SQLite or PostgreSQL
connection and reports a missing or unsupported database.

```ruby
Application = Facet::Application.new(
  cache: :sql,
  operations: ->(services) { Operations.new(cache: services.cache) }
)
```

The store uses the connection's current transaction; database errors propagate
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
the number deleted; the default limit is 1,000. Errors propagate to the caller.
