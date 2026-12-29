-- Migration: Add data limit and persistent counters
-- The Go runner executes each statement on its own and skips columns that already exist.
ALTER TABLE peers ADD COLUMN total_rx_bytes INTEGER DEFAULT 0;
ALTER TABLE peers ADD COLUMN total_tx_bytes INTEGER DEFAULT 0;
ALTER TABLE peers ADD COLUMN data_limit_gb INTEGER DEFAULT 0;
ALTER TABLE peers ADD COLUMN expires_at INTEGER;
