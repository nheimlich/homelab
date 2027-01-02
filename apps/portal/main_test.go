package main

import "testing"

func TestSanitizeScheme(t *testing.T) {
	tests := map[string]string{
		"http":       "http",
		"HTTPS":      "https",
		" https ":    "https",
		"javascript": "",
		"ftp":        "",
		"":           "",
	}
	for in, want := range tests {
		if got := sanitizeScheme(in); got != want {
			t.Errorf("sanitizeScheme(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestClassifyHealth(t *testing.T) {
	if got := classifyHealth(0, 0); got != "down" {
		t.Errorf("0/0 = %q, want down", got)
	}
	if got := classifyHealth(2, 0); got != "down" {
		t.Errorf("2/0 = %q, want down", got)
	}
	if got := classifyHealth(2, 1); got != "degraded" {
		t.Errorf("2/1 = %q, want degraded", got)
	}
	if got := classifyHealth(2, 2); got != "ready" {
		t.Errorf("2/2 = %q, want ready", got)
	}
}

func TestParsePromVal(t *testing.T) {
	if got := parsePromVal([]any{1234.0, "1.5"}); got != 1.5 {
		t.Errorf("got %v, want 1.5", got)
	}
	if got := parsePromVal([]any{1234.0}); got != 0 {
		t.Errorf("short slice got %v, want 0", got)
	}
	if got := parsePromVal([]any{1234.0, 99}); got != 0 {
		t.Errorf("non-string got %v, want 0", got)
	}
}

func TestFirstBackendRef(t *testing.T) {
	var rt httpRoute
	rt.Metadata.Namespace = "perses"
	rt.Spec.Rules = make([]struct {
		BackendRefs []struct {
			Name      string `json:"name"`
			Namespace string `json:"namespace"`
		} `json:"backendRefs"`
		Matches []struct {
			Path struct {
				Value string `json:"value"`
			} `json:"path"`
		} `json:"matches"`
	}, 2)
	// First rule is a redirect with no backendRefs; second rule has the backend.
	rt.Spec.Rules[1].BackendRefs = append(rt.Spec.Rules[1].BackendRefs, struct {
		Name      string `json:"name"`
		Namespace string `json:"namespace"`
	}{Name: "perses"})

	ns, name := firstBackendRef(rt)
	if ns != "perses" || name != "perses" {
		t.Errorf("got (%q, %q), want (perses, perses)", ns, name)
	}
}
