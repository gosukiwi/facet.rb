CREATE TABLE sessions (
  token_hash TEXT PRIMARY KEY NOT NULL,
  data TEXT NOT NULL,
  expires_at BIGINT NOT NULL
);
CREATE INDEX sessions_expiry ON sessions(expires_at);
