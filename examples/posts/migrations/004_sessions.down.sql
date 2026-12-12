DROP INDEX IF EXISTS sessions_expiry;

CREATE TABLE old_sessions (
  token_hash TEXT PRIMARY KEY NOT NULL,
  author_id INTEGER NOT NULL REFERENCES authors(id),
  expires_at INTEGER NOT NULL
);
INSERT INTO old_sessions (token_hash, author_id, expires_at)
  SELECT token_hash, CAST(json_extract(data, '$.author_id') AS INTEGER), expires_at
  FROM sessions
  WHERE json_extract(data, '$.author_id') IS NOT NULL;
DROP TABLE sessions;
ALTER TABLE old_sessions RENAME TO sessions;
CREATE INDEX sessions_expiry ON sessions(expires_at);
