CREATE TABLE facet_cache_entries (
  cache_key TEXT NOT NULL PRIMARY KEY COLLATE BINARY,
  payload TEXT NOT NULL,
  expires_at REAL NOT NULL
);

CREATE INDEX facet_cache_entries_expiry ON facet_cache_entries (expires_at, cache_key);
