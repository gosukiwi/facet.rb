CREATE TABLE new_sessions (
  token_hash TEXT PRIMARY KEY NOT NULL,
  data TEXT NOT NULL,
  expires_at INTEGER NOT NULL
);
INSERT INTO new_sessions (token_hash, data, expires_at)
  SELECT token_hash, '{"author_id":' || author_id || '}', expires_at FROM sessions;
DROP TABLE sessions;
ALTER TABLE new_sessions RENAME TO sessions;
CREATE INDEX sessions_expiry ON sessions(expires_at);
