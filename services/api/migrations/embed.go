// Package migrations holds the SQL files inside the binary, so the API does not
// depend on its working directory.
package migrations

import "embed"

//go:embed *.sql
var Files embed.FS
