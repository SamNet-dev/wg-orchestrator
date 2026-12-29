package config

import "testing"

func TestListenAddress(t *testing.T) {
	t.Setenv("SAMNET_DB_PATH", t.TempDir()+"/samnet.db")
	if c := Load(); c.ListenAddr != "127.0.0.1" || c.Validate() != nil {
		t.Errorf("default %q, %v", c.ListenAddr, c.Validate())
	}
	for addr, ok := range map[string]bool{"0.0.0.0": true, "::1": true, "10.100.0.1": true, "": false, "localhost:1": false} {
		t.Setenv("LISTEN_ADDR", addr)
		if err := Load().Validate(); (err == nil) != ok {
			t.Errorf("%q: %v", addr, err)
		}
	}
}
