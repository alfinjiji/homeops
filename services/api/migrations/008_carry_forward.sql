-- An overpayment that was carried onto later dues: how much of an occurrence's
-- payment came from another occurrence's overpayment. Undoing the source
-- takes these amounts back off.
CREATE TABLE occurrence_carries (
  source_id uuid NOT NULL REFERENCES bill_occurrences(id) ON DELETE CASCADE,
  target_id uuid NOT NULL REFERENCES bill_occurrences(id) ON DELETE CASCADE,
  cents bigint NOT NULL CHECK (cents > 0),
  PRIMARY KEY (source_id, target_id)
);
CREATE INDEX idx_carries_target ON occurrence_carries(target_id);
