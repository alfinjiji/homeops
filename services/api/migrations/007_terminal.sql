-- The SSH host key the terminal saw first for each target. A different key
-- later is refused, so a changed or impersonated server is not trusted.
CREATE TABLE terminal_host_keys (
  target text PRIMARY KEY,
  fingerprint text NOT NULL,
  first_seen_at timestamptz NOT NULL DEFAULT now()
);
