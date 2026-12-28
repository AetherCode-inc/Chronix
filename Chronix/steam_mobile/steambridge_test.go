package steambridge

import (
	"reflect"
	"strings"
	"testing"
)

func TestParseGameIDs(t *testing.T) {
	ids, err := parseGameIDs(`["730","440","730"]`)
	if err != nil {
		t.Fatalf("parseGameIDs returned an error: %v", err)
	}
	if want := []uint64{730, 440}; !reflect.DeepEqual(ids, want) {
		t.Fatalf("parseGameIDs() = %v, want %v", ids, want)
	}
}

func TestParseGameIDsAllowsEmptyList(t *testing.T) {
	ids, err := parseGameIDs(`[]`)
	if err != nil {
		t.Fatalf("parseGameIDs returned an error: %v", err)
	}
	if len(ids) != 0 {
		t.Fatalf("parseGameIDs() = %v, want an empty list", ids)
	}
}

func TestParseGameIDsRejectsInvalidIDs(t *testing.T) {
	for _, encoded := range []string{`["0"]`, `["not-an-app-id"]`, `[730]`, `null`} {
		if _, err := parseGameIDs(encoded); err == nil {
			t.Errorf("parseGameIDs(%q) succeeded, want an error", encoded)
		}
	}
}

func TestParseGameIDsEnforcesLimit(t *testing.T) {
	ids := make([]string, 33)
	for i := range ids {
		ids[i] = "1"
	}
	encoded := `["` + strings.Join(ids, `","`) + `"]`
	if _, err := parseGameIDs(encoded); err == nil {
		t.Fatal("parseGameIDs accepted more than 32 AppIDs")
	}
}
