package homeopsnet

import "testing"

func TestStartRequiresArguments(t *testing.T) {
	if _, err := Start("", "h", "", ""); err == nil {
		t.Fatal("expected an error for empty state dir and target")
	}
	Stop() // no-op when not running
	Stop()
}
