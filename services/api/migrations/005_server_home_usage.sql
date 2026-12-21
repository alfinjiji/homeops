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
