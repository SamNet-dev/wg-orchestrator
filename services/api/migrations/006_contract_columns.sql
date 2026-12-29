-- Why a peer is disabled ('manual', 'limit', 'expired'); NULL on a disabled row counts as 'manual'
ALTER TABLE peers ADD COLUMN disabled_reason TEXT;

-- Set when a user logs in with the old public default password
ALTER TABLE users ADD COLUMN must_change_password INTEGER DEFAULT 0;

-- Failed logins per user and address, so a stranger cannot lock the real admin out
CREATE TABLE IF NOT EXISTS login_attempts (
    username TEXT NOT NULL,
    ip TEXT NOT NULL,
    fails INTEGER NOT NULL,
    last_at INTEGER NOT NULL,
    PRIMARY KEY (username, ip)
);
