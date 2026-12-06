-- HomeOps 002 (Phase 3): grocery batches + bill receipt attachments.
-- Additive-only migration (plan §7 Phase 3, tasks 3.1a / 3.3).

CREATE TABLE grocery_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  grocery_item_id uuid NOT NULL REFERENCES grocery_items(id) ON DELETE CASCADE,
  quantity numeric(12,3) NOT NULL CHECK (quantity >= 0),
  expiry_date date NULL,
  purchased_at timestamptz NOT NULL DEFAULT now(),
  note text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_batches_item_expiry ON grocery_batches(grocery_item_id, expiry_date);
CREATE TRIGGER trg_batches_updated BEFORE UPDATE ON grocery_batches
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Backfill one batch per item from its Phase-1 quantity/expiry snapshot.
INSERT INTO grocery_batches(grocery_item_id, quantity, expiry_date)
SELECT id, quantity, expiry_date FROM grocery_items
WHERE quantity > 0 OR expiry_date IS NOT NULL;

ALTER TABLE stock_movements
  ADD COLUMN batch_id uuid NULL REFERENCES grocery_batches(id) ON DELETE SET NULL;
CREATE INDEX idx_movements_batch ON stock_movements(batch_id);

CREATE TABLE receipt_files (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bill_occurrence_id uuid NOT NULL REFERENCES bill_occurrences(id) ON DELETE CASCADE,
  filename text NOT NULL,
  content_type text NOT NULL,
  size_bytes bigint NOT NULL CHECK (size_bytes >= 0),
  storage_path text NOT NULL,
  uploaded_by uuid NOT NULL REFERENCES users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_receipts_occurrence ON receipt_files(bill_occurrence_id, created_at DESC);
