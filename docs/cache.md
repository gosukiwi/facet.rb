# In-memory cache

Apps can opt into a per-process cache and pass it to their operations. Create
one store and reuse it across the operation objects for that process's handler
slots:

```ruby
require "facet/cache"

module Application
  CACHE = Facet::Cache::MemoryStore.new

  def self.operations(build, args)
    Operations.new(cache: CACHE)
  end
end
```

An operation can read, calculate, and write a value, and another operation can
explicitly invalidate it:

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

By default, the store holds up to 1,000 entries, 16 MiB of key plus encoded
value bytes, and 256 KiB per encoded value. Override these with `max_entries:`,
`max_bytes:`, and `max_value_bytes:` when creating the store. Expired entries
are reclaimed when space is needed; the least recently used live entries are
then evicted as needed. `write` returns `false` when an encoded value or its
key plus value cannot fit, and leaves any previous entry for that key intact.
Invalid keys, values, TTLs, and limits raise `ArgumentError`.

Each store is local to one process, so workers do not share cache entries or
invalidation. A development server restart clears its cache. The store locks
individual reads, writes, and deletes, but does not lock the work between a
miss and a write. Concurrent misses can therefore calculate the same value
more than once.
