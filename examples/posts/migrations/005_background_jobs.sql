CREATE TABLE facet_jobs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  arguments_json TEXT,
  status TEXT NOT NULL CHECK (status IN ('queued', 'running', 'succeeded', 'failed')),
  attempt INTEGER NOT NULL DEFAULT 0,
  enqueued_at INTEGER NOT NULL,
  available_at INTEGER NOT NULL,
  finished_at INTEGER,
  token TEXT,
  lease_expires_at INTEGER,
  last_error TEXT NOT NULL DEFAULT ''
);

CREATE INDEX facet_jobs_runnable ON facet_jobs (available_at, id) WHERE status = 'queued';
CREATE INDEX facet_jobs_leases ON facet_jobs (lease_expires_at, id) WHERE status = 'running';
CREATE INDEX facet_jobs_history ON facet_jobs (finished_at DESC, id DESC) WHERE status = 'succeeded' OR status = 'failed';
CREATE INDEX facet_jobs_history_status ON facet_jobs (status, finished_at DESC, id DESC) WHERE status = 'succeeded' OR status = 'failed';
