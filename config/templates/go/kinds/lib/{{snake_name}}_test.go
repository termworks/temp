package {{snake_name}}

import "testing"

func TestGreeting(t *testing.T) {
	if got := Greeting(); got != "hello from {{kebab_name}}" {
		t.Fatalf("unexpected greeting: %q", got)
	}
}
