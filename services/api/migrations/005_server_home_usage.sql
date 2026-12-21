-- Live server metrics, house utilities, and past bill payments.

-- Uptime, network speed, power draw and the host status report, per sample.
ALTER TABLE host_samples ADD COLUMN extra jsonb NULL;

-- "Electricity" under Server measured nothing without a smart plug. It now
-- means the server's own power draw; house electricity comes from bills.
ALTER TABLE usage_metrics DROP CONSTRAINT usage_metrics_source_check;
ALTER TABLE usage_metrics ADD CONSTRAINT usage_metrics_source_check
  CHECK (source IN ('plug','net_counters','storage','bills','manual','server_power'));
UPDATE usage_metrics SET name='Server power', source='server_power'
  WHERE key='electricity' AND source='plug' AND NOT (config ? 'url');
UPDATE usage_metrics SET name='Network' WHERE key='internet' AND name='Internet';

-- The agent used to report its own container's traffic instead of the
-- server's, so those readings are meaningless and would distort the totals.
DELETE FROM usage_counters WHERE metric_id IN
  (SELECT id FROM usage_metrics WHERE source='net_counters');

-- Units consumed (kWh, kL, …) as printed on a bill.
ALTER TABLE bills ADD COLUMN unit text NULL;
ALTER TABLE bill_occurrences ADD COLUMN units numeric(12,3) NULL
  CHECK (units IS NULL OR units >= 0);
-- Payments recorded after the fact are removed (not reset) when undone.
ALTER TABLE bill_occurrences ADD COLUMN manual boolean NOT NULL DEFAULT false;

-- A bill added after its reminder dates got one reminder for each of them at
-- once. Keep the newest per payment and file the rest as done.
UPDATE reminders r SET status='done', completed_at=now()
WHERE r.kind='bill' AND r.status='pending' AND r.scheduled_for <= now()
  AND EXISTS (
    SELECT 1 FROM reminders n
    WHERE n.bill_occurrence_id = r.bill_occurrence_id AND n.status='pending'
      AND n.scheduled_for <= now()
      AND (n.scheduled_for, n.id) > (r.scheduled_for, r.id));

-- Readable amounts in reminders that are still open ("INR 1840.00", not paise).
UPDATE reminders r SET body = concat_ws(' · ', NULLIF(b.provider, ''),
    'due ' || to_char(o.due_date, 'FMDD Mon YYYY'),
    'expected ' || b.currency || ' ' ||
      to_char(COALESCE(o.expected_amount_cents, b.expected_amount_cents) / 100.0, 'FM999999990.00'))
FROM bill_occurrences o JOIN bills b ON b.id = o.bill_id
WHERE r.bill_occurrence_id = o.id AND r.kind='bill' AND r.status <> 'done';
