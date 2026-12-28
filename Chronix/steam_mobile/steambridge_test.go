package steambridge

import (
	"reflect"
	"strconv"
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

func TestParseGameIDsAccepts32UniqueIDs(t *testing.T) {
	ids := make([]string, 32)
	for i := range ids {
		ids[i] = strconv.Itoa(i + 1)
	}
	encoded := `["` + strings.Join(ids, `","`) + `"]`

	parsed, err := parseGameIDs(encoded)
	if err != nil {
		t.Fatalf("parseGameIDs returned an error for 32 unique IDs: %v", err)
	}
	if len(parsed) != 32 {
		t.Fatalf("parseGameIDs returned %d IDs, want 32", len(parsed))
	}
}

func TestPlayingSessionRefreshIsConsumedOnce(t *testing.T) {
	bridge := NewSteamBridge()
	bridge.mu.Lock()
	bridge.playingBlocked = true
	bridge.playingRefreshRequired = true
	bridge.mu.Unlock()

	if !bridge.IsPlayingBlocked() {
		t.Fatal("IsPlayingBlocked() = false, want true")
	}
	if !bridge.ConsumePlayingSessionRefresh() {
		t.Fatal("ConsumePlayingSessionRefresh() = false, want true on first call")
	}
	if bridge.ConsumePlayingSessionRefresh() {
		t.Fatal("ConsumePlayingSessionRefresh() = true after the flag was consumed")
	}

	bridge.mu.Lock()
	bridge.playingBlocked = false
	bridge.mu.Unlock()
	if bridge.IsPlayingBlocked() {
		t.Fatal("IsPlayingBlocked() = true after session was unblocked")
	}
}
