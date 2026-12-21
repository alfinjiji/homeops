-- External storage pool: identical uploads by different members share one file.
CREATE INDEX idx_media_household_sha ON media_items(household_id, sha256);
