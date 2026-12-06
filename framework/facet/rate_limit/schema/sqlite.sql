CREATE TABLE rate_limits (
  policy TEXT NOT NULL,
  key TEXT NOT NULL,
  count INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  PRIMARY KEY (policy, key)
);
CREATE INDEX rate_limits_expiry ON rate_limits(expires_at);
