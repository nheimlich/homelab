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
