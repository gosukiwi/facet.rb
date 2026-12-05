CREATE TABLE facet_cache_entries (
  cache_key TEXT COLLATE "C" PRIMARY KEY,
  payload TEXT NOT NULL,
  expires_at DOUBLE PRECISION NOT NULL
);

CREATE INDEX facet_cache_entries_expiry ON facet_cache_entries (expires_at, cache_key);
