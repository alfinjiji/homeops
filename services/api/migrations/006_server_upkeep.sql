-- Server cleanup history and alert state. Only adds tables.

-- One row per cleanup action an admin asked for.
CREATE TABLE host_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  host_id uuid NULL REFERENCES server_hosts(id) ON DELETE SET NULL,
  action text NOT NULL CHECK (action IN ('docker_leftovers','packages','logs','old_snaps','scan')),
  status text NOT NULL DEFAULT 'requested' CHECK (status IN ('requested','succeeded','failed')),
  actor_id uuid NULL REFERENCES users(id) ON DELETE SET NULL,
  freed_bytes bigint NULL CHECK (freed_bytes IS NULL OR freed_bytes >= 0),
  detail text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  finished_at timestamptz NULL
);
CREATE INDEX idx_host_jobs_created ON host_jobs(created_at DESC);
-- A second request for an action that is still running is refused.
CREATE UNIQUE INDEX idx_host_jobs_one_running ON host_jobs(action) WHERE status = 'requested';

-- Problems found on the server, so each one is reported once and closed when
-- it goes away.
CREATE TABLE host_alerts (
  host_id uuid NOT NULL REFERENCES server_hosts(id) ON DELETE CASCADE,
  key text NOT NULL,
  since timestamptz NOT NULL DEFAULT now(),
  cleared_at timestamptz NULL,
  PRIMARY KEY (host_id, key)
);
