-- Phases 4-6: paired devices, media library, host health and usage metrics.
-- See docs/plans/anywhere-media-health.md.

-- ---------------------------------------------------------------- devices
CREATE TABLE devices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  name text NOT NULL,
  platform text NOT NULL CHECK (platform IN ('android','ios','windows','linux','macos','web')),
  tailnet_node_id text NULL,
  session_family uuid NULL,
  last_seen_at timestamptz NULL,
  revoked_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_devices_user ON devices(user_id) WHERE revoked_at IS NULL;

CREATE TABLE pairing_codes (
  code_hash text PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  created_by uuid NOT NULL REFERENCES users(id),
  tailnet_key_id text NULL,
  expires_at timestamptz NOT NULL,
  used_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE users ADD COLUMN media_default_private boolean NOT NULL DEFAULT false;

-- ------------------------------------------------------------------ media
CREATE TABLE media_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  owner_id uuid NOT NULL REFERENCES users(id),
  device_id uuid NULL REFERENCES devices(id) ON DELETE SET NULL,
  sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  filename text NOT NULL,
  mime text NOT NULL,
  kind text NOT NULL CHECK (kind IN ('photo','video')),
  size_bytes bigint NOT NULL CHECK (size_bytes >= 0),
  taken_at timestamptz NOT NULL,
  source_folder text NULL,
  visibility text NOT NULL DEFAULT 'shared' CHECK (visibility IN ('shared','private')),
  storage_path text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz NULL,
  UNIQUE (household_id, owner_id, sha256)
);
CREATE INDEX idx_media_timeline ON media_items(household_id, taken_at DESC, id DESC)
  WHERE deleted_at IS NULL;

CREATE TABLE media_uploads (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  device_id uuid NULL REFERENCES devices(id) ON DELETE SET NULL,
  sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  size_bytes bigint NOT NULL CHECK (size_bytes >= 0),
  received_bytes bigint NOT NULL DEFAULT 0,
  meta jsonb NOT NULL,
  temp_path text NOT NULL,
  expires_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (owner_id, sha256)
);

-- ----------------------------------------------------------- host health
CREATE TABLE host_samples (
  host_id uuid NOT NULL REFERENCES server_hosts(id) ON DELETE CASCADE,
  resolution text NOT NULL CHECK (resolution IN ('raw','hour')),
  ts timestamptz NOT NULL,
  cpu_pct real NULL,
  mem_used_bytes bigint NULL,
  mem_total_bytes bigint NULL,
  load1 real NULL, load5 real NULL, load15 real NULL,
  temp_c real NULL,
  battery jsonb NULL,
  disks jsonb NULL,
  net_rx_bytes bigint NULL,
  net_tx_bytes bigint NULL,
  PRIMARY KEY (host_id, resolution, ts)
);

-- ----------------------------------------------------------------- usage
CREATE TABLE usage_metrics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  key text NOT NULL,
  name text NOT NULL,
  unit text NOT NULL,
  source text NOT NULL CHECK (source IN ('plug','net_counters','storage','bills','manual')),
  config jsonb NOT NULL DEFAULT '{}'::jsonb,
  cycle_day int NOT NULL DEFAULT 1 CHECK (cycle_day BETWEEN 1 AND 28),
  history_months int NOT NULL DEFAULT 6 CHECK (history_months IN (6,12)),
  alert_threshold numeric NULL,
  sort int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (household_id, key)
);

CREATE TABLE usage_readings (
  metric_id uuid NOT NULL REFERENCES usage_metrics(id) ON DELETE CASCADE,
  period_start date NOT NULL,
  value numeric NOT NULL CHECK (value >= 0),
  PRIMARY KEY (metric_id, period_start)
);

-- Cumulative counters (plug Wh, network bytes). A decrease means the device
-- reset: the engine starts a new baseline and never produces negative usage.
CREATE TABLE usage_counters (
  metric_id uuid NOT NULL REFERENCES usage_metrics(id) ON DELETE CASCADE,
  ts timestamptz NOT NULL,
  counter numeric NOT NULL,
  PRIMARY KEY (metric_id, ts)
);
