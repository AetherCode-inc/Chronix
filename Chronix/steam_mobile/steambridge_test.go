package steambridge

import (
	"context"
	"errors"
	"reflect"
	"strconv"
	"strings"
	"testing"
	"time"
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

func TestConnectSteamRetriesTransientFailures(t *testing.T) {
	attempts := 0
	endpoint, err := connectSteamWithRetry(context.Background(), func(context.Context) (string, error) {
		attempts++
		if attempts == 1 {
			return "", errors.New("temporary VPN route failure")
		}
		return "cmp1-eu1.steamserver.net:443", nil
	})
	if err != nil {
		t.Fatalf("connectSteamWithRetry returned an error: %v", err)
	}
	if endpoint != "cmp1-eu1.steamserver.net:443" {
		t.Fatalf("connectSteamWithRetry endpoint = %q", endpoint)
	}
	if attempts != 2 {
		t.Fatalf("connectSteamWithRetry attempts = %d, want 2", attempts)
	}
}

func TestConnectSteamRetryStopsWhenCancelled(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	attempts := 0
	_, err := connectSteamWithRetry(ctx, func(context.Context) (string, error) {
		attempts++
		cancel()
		return "", errors.New("network unavailable")
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("connectSteamWithRetry error = %v, want context.Canceled", err)
	}
	if attempts != 1 {
		t.Fatalf("connectSteamWithRetry attempts = %d, want 1", attempts)
	}
}

func TestSteamPresenceLoginGateWaitsForBothEvents(t *testing.T) {
	var logonFirst steamPresenceLoginGate
	logonFirst.markLoggedOn()
	if logonFirst.ready() {
		t.Fatal("presence gate opened before AccountInfoEvent")
	}
	logonFirst.markAccountInfoReceived()
	if !logonFirst.ready() {
		t.Fatal("presence gate did not open after both events")
	}

	var accountInfoFirst steamPresenceLoginGate
	accountInfoFirst.markAccountInfoReceived()
	if accountInfoFirst.ready() {
		t.Fatal("presence gate opened before LoggedOnEvent")
	}
	accountInfoFirst.markLoggedOn()
	if !accountInfoFirst.ready() {
		t.Fatal("presence gate did not open when LoggedOnEvent arrived second")
	}
}

func TestNewSteamBridgeUsesNonZeroLoginID(t *testing.T) {
	bridge := NewSteamBridge()
	if bridge.loginID == 0 {
		t.Fatal("NewSteamBridge created a zero LoginID")
	}
}

func TestLoggedInElsewhereUsesIncreasingRetryCooldown(t *testing.T) {
	bridge := NewSteamBridge()
	if got := bridge.markPlayingBlockedAfterLoggedInElsewhere(); got != 30*time.Second {
		t.Fatalf("first cooldown = %s, want 30s", got)
	}
	if !bridge.IsPlayingBlocked() {
		t.Fatal("playing state should be blocked during cooldown")
	}

	bridge.mu.Lock()
	bridge.playingBlockedUntil = time.Now().Add(-time.Second)
	bridge.mu.Unlock()
	if bridge.IsPlayingBlocked() {
		t.Fatal("playing state should unblock after cooldown expires")
	}
	if !bridge.ConsumePlayingSessionRefresh() {
		t.Fatal("cooldown expiry should request a fresh GamesPlayed submission")
	}
	if got := bridge.markPlayingBlockedAfterLoggedInElsewhere(); got != 60*time.Second {
		t.Fatalf("second cooldown = %s, want 60s", got)
	}
}
