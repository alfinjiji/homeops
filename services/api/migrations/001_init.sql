-- HomeOps 001: initial schema (plan §4). Additive-only migrations from here on.
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS citext;
CREATE EXTENSION IF NOT EXISTS pg_trgm;

CREATE OR REPLACE FUNCTION set_updated_at() RETURNS trigger AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TABLE households (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  timezone text NOT NULL DEFAULT 'UTC',
  default_currency char(3) NOT NULL DEFAULT 'INR',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE users (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email citext NOT NULL UNIQUE,
  display_name text NOT NULL,
  password_hash text NOT NULL,
  telegram_chat_id bigint NULL,
  telegram_link_code_hash text NULL,
  telegram_link_expires_at timestamptz NULL,
  timezone text NULL,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE household_members (
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  role text NOT NULL CHECK (role IN ('admin','member')),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (household_id, user_id)
);

CREATE TABLE sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  family_id uuid NOT NULL,
  refresh_token_hash text NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz NULL,
  device_label text NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_sessions_user ON sessions(user_id);

CREATE TABLE invites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  email citext NOT NULL,
  code_hash text NOT NULL UNIQUE,
  role text NOT NULL DEFAULT 'member' CHECK (role IN ('admin','member')),
  expires_at timestamptz NOT NULL,
  invited_by uuid NOT NULL REFERENCES users(id),
  accepted_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_invites_email ON invites(email);

CREATE TABLE categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('bill','grocery')),
  name text NOT NULL,
  icon text NULL,
  sort_order int NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (household_id, kind, name)
);
CREATE INDEX idx_categories_household_kind ON categories(household_id, kind);

CREATE TABLE bills (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  category_id uuid NULL REFERENCES categories(id) ON DELETE SET NULL,
  name text NOT NULL,
  provider text NULL,
  account_ref_masked text NULL,
  interval_months int NOT NULL CHECK (interval_months >= 1),
  anchor_day int NOT NULL CHECK (anchor_day BETWEEN 1 AND 31),
  expected_amount_cents bigint NULL CHECK (expected_amount_cents IS NULL OR expected_amount_cents >= 0),
  currency char(3) NOT NULL,
  reminder_lead_days int[] NOT NULL DEFAULT ARRAY[7,1,0],
  payment_method_default text NULL,
  notes text NULL,
  is_active boolean NOT NULL DEFAULT true,
  archived_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_bills_household_active ON bills(household_id, is_active) WHERE archived_at IS NULL;
CREATE TRIGGER trg_bills_updated BEFORE UPDATE ON bills FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE bill_occurrences (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bill_id uuid NOT NULL REFERENCES bills(id) ON DELETE CASCADE,
  period_start date NULL,
  period_end date NULL,
  due_date date NOT NULL,
  expected_amount_cents bigint NULL,
  paid_amount_cents bigint NULL,
  paid_at date NULL,
  status text NOT NULL DEFAULT 'upcoming' CHECK (status IN ('upcoming','paid','partial')),
  payment_method text NULL,
  reference text NULL,
  paid_by uuid NULL REFERENCES users(id) ON DELETE SET NULL,
  note text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (bill_id, due_date)
);
CREATE INDEX idx_occ_bill_due ON bill_occurrences(bill_id, due_date DESC);
CREATE INDEX idx_occ_open_due ON bill_occurrences(due_date) WHERE paid_at IS NULL;
CREATE TRIGGER trg_occ_updated BEFORE UPDATE ON bill_occurrences FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE grocery_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  category_id uuid NULL REFERENCES categories(id) ON DELETE SET NULL,
  name text NOT NULL,
  location text NOT NULL CHECK (location IN ('pantry','fridge','freezer','other')),
  unit text NOT NULL,
  quantity numeric(12,3) NOT NULL DEFAULT 0 CHECK (quantity >= 0),
  low_stock_threshold numeric(12,3) NULL CHECK (low_stock_threshold IS NULL OR low_stock_threshold >= 0),
  expiry_date date NULL,
  notes text NULL,
  archived_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX uq_grocery_name_location
  ON grocery_items(household_id, lower(name), location) WHERE archived_at IS NULL;
CREATE INDEX idx_grocery_household_location ON grocery_items(household_id, location) WHERE archived_at IS NULL;
CREATE TRIGGER trg_grocery_updated BEFORE UPDATE ON grocery_items FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE shopping_lists (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  name text NOT NULL,
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','done')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_shopping_household_status ON shopping_lists(household_id, status);
CREATE TRIGGER trg_shopping_updated BEFORE UPDATE ON shopping_lists FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE shopping_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  list_id uuid NOT NULL REFERENCES shopping_lists(id) ON DELETE CASCADE,
  grocery_item_id uuid NULL REFERENCES grocery_items(id) ON DELETE SET NULL,
  name text NOT NULL,
  quantity_needed numeric(12,3) NULL,
  unit text NULL,
  checked boolean NOT NULL DEFAULT false,
  checked_by uuid NULL REFERENCES users(id) ON DELETE SET NULL,
  checked_at timestamptz NULL,
  added_by uuid NOT NULL REFERENCES users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_shopping_items_list ON shopping_items(list_id, checked);

CREATE TABLE stock_movements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  grocery_item_id uuid NOT NULL REFERENCES grocery_items(id) ON DELETE CASCADE,
  delta numeric(12,3) NOT NULL CHECK (delta <> 0),
  kind text NOT NULL CHECK (kind IN ('restock','consume','adjust','expired','purchase')),
  actor_id uuid NOT NULL REFERENCES users(id),
  shopping_item_id uuid NULL REFERENCES shopping_items(id) ON DELETE SET NULL,
  client_op_id text NULL,
  note text NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_movements_item_created ON stock_movements(grocery_item_id, created_at DESC);
CREATE UNIQUE INDEX uq_movements_client_op ON stock_movements(client_op_id) WHERE client_op_id IS NOT NULL;

CREATE TABLE notes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  title text NOT NULL,
  body text NOT NULL DEFAULT '',
  pinned boolean NOT NULL DEFAULT false,
  tags text[] NOT NULL DEFAULT ARRAY[]::text[],
  author_id uuid NOT NULL REFERENCES users(id),
  last_editor_id uuid NOT NULL REFERENCES users(id),
  archived_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_notes_household ON notes(household_id, pinned DESC, updated_at DESC) WHERE archived_at IS NULL;
CREATE INDEX idx_notes_search ON notes USING gin ((title || ' ' || body) gin_trgm_ops);
CREATE TRIGGER trg_notes_updated BEFORE UPDATE ON notes FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE reminders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('bill','standalone','expiry','low_stock','server')),
  title text NOT NULL,
  body text NULL,
  scheduled_for timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','done','snoozed')),
  snoozed_until timestamptz NULL,
  bill_id uuid NULL REFERENCES bills(id) ON DELETE CASCADE,
  bill_occurrence_id uuid NULL REFERENCES bill_occurrences(id) ON DELETE CASCADE,
  grocery_item_id uuid NULL REFERENCES grocery_items(id) ON DELETE CASCADE,
  assigned_to uuid NULL REFERENCES users(id) ON DELETE SET NULL,
  created_by uuid NULL REFERENCES users(id) ON DELETE SET NULL,
  completed_by uuid NULL REFERENCES users(id) ON DELETE SET NULL,
  completed_at timestamptz NULL,
  dedupe_key text NOT NULL UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_reminders_household_status ON reminders(household_id, status, scheduled_for);
CREATE TRIGGER trg_reminders_updated BEFORE UPDATE ON reminders FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE notification_deliveries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reminder_id uuid NOT NULL REFERENCES reminders(id) ON DELETE CASCADE,
  channel text NOT NULL CHECK (channel IN ('in_app','local','telegram','email')),
  recipient_id uuid NULL REFERENCES users(id) ON DELETE CASCADE,
  status text NOT NULL DEFAULT 'sent' CHECK (status IN ('sent','failed','skipped')),
  external_id text NULL,
  error text NULL,
  sent_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (reminder_id, channel, recipient_id)
);
CREATE INDEX idx_deliveries_status ON notification_deliveries(status, sent_at);

CREATE TABLE server_hosts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  hostname text NOT NULL UNIQUE,
  agent_last_seen_at timestamptz NULL,
  meta jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER trg_hosts_updated BEFORE UPDATE ON server_hosts FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE server_services (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  host_id uuid NOT NULL REFERENCES server_hosts(id) ON DELETE CASCADE,
  compose_project text NOT NULL,
  service_name text NOT NULL,
  container_name text NULL,
  image text NULL,
  status text NOT NULL,
  health text NULL,
  cpu_percent numeric NULL,
  mem_bytes bigint NULL,
  snapshot_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (host_id, service_name)
);
CREATE INDEX idx_services_host_status ON server_services(host_id, status);

CREATE TABLE server_actions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  host_id uuid NULL REFERENCES server_hosts(id) ON DELETE SET NULL,
  service_name text NOT NULL,
  action text NOT NULL CHECK (action IN ('start','stop','restart')),
  actor_id uuid NOT NULL REFERENCES users(id),
  status text NOT NULL CHECK (status IN ('requested','succeeded','failed')),
  error text NULL,
  finished_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_server_actions_service ON server_actions(service_name, created_at DESC);

CREATE TABLE audit_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  actor_id uuid NOT NULL REFERENCES users(id),
  entity text NOT NULL,
  entity_id uuid NOT NULL,
  action text NOT NULL,
  payload jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_audit_entity ON audit_events(entity, entity_id);
