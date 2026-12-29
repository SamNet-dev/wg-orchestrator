-- 'total' = the data limit counts everything, 'monthly' = usage starts at 0 on the 1st (UTC)
ALTER TABLE peers ADD COLUMN limit_period TEXT DEFAULT 'total';
ALTER TABLE peers ADD COLUMN period_start INTEGER;

-- What the client sends through the tunnel. NULL = everything, else a comma list of
-- networks; the word vpn stands for the VPN subnet
ALTER TABLE peers ADD COLUMN client_routes TEXT;
