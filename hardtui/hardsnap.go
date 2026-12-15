// Package hardsnap espone il motore bash, cosi' il binario della TUI lo contiene.
package hardsnap

import _ "embed"

//go:embed hardsnap.sh
var Script []byte
