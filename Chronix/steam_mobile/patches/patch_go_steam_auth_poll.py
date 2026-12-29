#!/usr/bin/env python3
"""Patch the pinned go-steam dependency for Android Steam Guard/network recovery."""
from pathlib import Path
import shutil
import subprocess
import sys


RETRY_HELPER = r"""
// doAuthRequestWithRetry applies a bounded timeout to each Steam auth HTTP
// request and retries transient network/server failures, including VPN hiccups.
func doAuthRequestWithRetry(ctx context.Context, client *http.Client, request *http.Request) (*http.Response, error) {
	boundedClient := *client
	if boundedClient.Timeout <= 0 || boundedClient.Timeout > 20*time.Second {
		boundedClient.Timeout = 20 * time.Second
	}

	var lastErr error
	for attempt := 0; attempt < 4; attempt++ {
		currentRequest := request
		if attempt > 0 {
			currentRequest = request.Clone(ctx)
			if request.Body != nil {
				if request.GetBody == nil {
					return nil, errors.New("Steam auth request body cannot be replayed")
				}
				body, err := request.GetBody()
				if err != nil {
					return nil, errors.Wrap(err, "reopen Steam auth request body")
				}
				currentRequest.Body = body
			}
		}

		response, err := boundedClient.Do(currentRequest)
		if err != nil {
			if ctx.Err() != nil {
				return nil, ctx.Err()
			}
			lastErr = err
		} else {
			retryableStatus := response.StatusCode == http.StatusRequestTimeout ||
				response.StatusCode == http.StatusTooEarly ||
				response.StatusCode == http.StatusTooManyRequests ||
				response.StatusCode >= http.StatusInternalServerError
			if !retryableStatus || attempt == 3 {
				return response, nil
			}
			_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 64*1024))
			_ = response.Body.Close()
			lastErr = errors.Errorf("Steam auth endpoint returned HTTP %d", response.StatusCode)
		}

		if attempt == 3 {
			return nil, lastErr
		}
		delay := time.Duration(1<<attempt) * 500 * time.Millisecond
		timer := time.NewTimer(delay)
		select {
		case <-ctx.Done():
			if !timer.Stop() {
				select {
				case <-timer.C:
				default:
				}
			}
			return nil, ctx.Err()
		case <-timer.C:
		}
	}
	return nil, lastErr
}

"""


def replace_once(content: str, old: str, new: str, description: str) -> str:
    count = content.count(old)
    if count == 0:
        if new in content:
            return content
        raise SystemExit(f"Could not locate {description}; refusing an unverified go-steam patch.")
    if count != 1:
        raise SystemExit(f"Found {count} copies of {description}; refusing an ambiguous go-steam patch.")
    return content.replace(old, new)


def main() -> int:
    project_root = Path(__file__).resolve().parents[1]
    module_copy = project_root / ".go-steam"
    if not module_copy.exists():
        result = subprocess.run(
            ["go", "list", "-m", "-f", "{{.Dir}}", "github.com/paralin/go-steam"],
            check=True,
            capture_output=True,
            text=True,
        )
        module_source = Path(result.stdout.strip())
        if not (module_source / "go.mod").is_file():
            raise SystemExit(f"Unexpected go-steam module directory: {module_source}")
        shutil.copytree(
            module_source,
            module_copy,
            ignore=shutil.ignore_patterns(".git"),
        )

    auth_source = module_copy / "auth_session.go"
    details_source = module_copy / "logon-details.go"
    logon_source = module_copy / "auth.go"
    for source in (auth_source, details_source, logon_source):
        if not source.is_file():
            raise SystemExit(f"Required go-steam source was not found: {source}")
        source.chmod(source.stat().st_mode | 0o200)

    auth_content = auth_source.read_text(encoding="utf-8")
    details_content = details_source.read_text(encoding="utf-8")
    logon_content = logon_source.read_text(encoding="utf-8")

    # Steam may rotate an expired mobile challenge. PollAuthSessionStatus then
    # supplies a new client_id and challenge URL; all subsequent polls must use it.
    auth_content = replace_once(
        auth_content,
        "maxPollAttempts           = 10",
        "maxPollAttempts           = 480",
        "Steam Guard polling limit",
    )

    if "if details.OnSteamID != nil" not in auth_content:
        auth_content = replace_once(
            auth_content,
            "\tconfirmations, err := a.submitAvailableSteamGuardCode(ctx, beginResp, details)",
            """\tif details.OnSteamID != nil && beginResp.GetSteamid() != 0 {
\t\tdetails.OnSteamID(beginResp.GetSteamid())
\t}
\tconfirmations, err := a.submitAvailableSteamGuardCode(ctx, beginResp, details)""",
            "initial auth SteamID callback",
        )

    if "clientID := beginResp.GetClientId()" not in auth_content:
        auth_content = replace_once(
            auth_content,
            "\tfor attempt := range maxPollAttempts {",
            """\tclientID := beginResp.GetClientId()
\tlastChallengeURL := ""
\tremoteInteractionReported := false
\tfor attempt := range maxPollAttempts {""",
            "Steam Guard polling loop",
        )
    auth_content = replace_once(
        auth_content,
        "ClientId:  uint64Ptr(beginResp.GetClientId()),",
        "ClientId:  uint64Ptr(clientID),",
        "poll client_id",
    )

    poll_response_anchor = """\t\tif err := a.authServiceCall(ctx, http.MethodPost, "PollAuthSessionStatus", &CAuthentication_PollAuthSessionStatus_Request{
\t\t\tClientId:  uint64Ptr(clientID),
\t\t\tRequestId: beginResp.GetRequestId(),
\t\t}, pollResp); err != nil {
\t\t\treturn "", err
\t\t}
"""
    poll_response_addition = poll_response_anchor + """\t\tchallengeChanged := false
\t\tif rotatedClientID := pollResp.GetNewClientId(); rotatedClientID != 0 && rotatedClientID != clientID {
\t\t\tclientID = rotatedClientID
\t\t\tchallengeChanged = true
\t\t}
\t\tif challengeURL := pollResp.GetNewChallengeUrl(); challengeURL != "" && challengeURL != lastChallengeURL {
\t\t\tlastChallengeURL = challengeURL
\t\t\tchallengeChanged = true
\t\t}
\t\tif challengeChanged && details.AuthProgress != nil {
\t\t\tdetails.AuthProgress("steam_guard_challenge_renewed")
\t\t}
\t\tif pollResp.GetHadRemoteInteraction() && !remoteInteractionReported {
\t\t\tremoteInteractionReported = true
\t\t\tif details.AuthProgress != nil {
\t\t\t\tdetails.AuthProgress("steam_guard_remote_interaction")
\t\t\t}
\t\t}
"""
    if "if rotatedClientID := pollResp.GetNewClientId();" not in auth_content:
        auth_content = replace_once(
            auth_content,
            poll_response_anchor,
            poll_response_addition,
            "Steam Guard poll response handling",
        )

    if "func doAuthRequestWithRetry(" not in auth_content:
        auth_content = replace_once(
            auth_content,
            "func (a *Auth) authServiceCall",
            RETRY_HELPER + "func (a *Auth) authServiceCall",
            "auth HTTP retry helper insertion point",
        )
    auth_content = replace_once(
        auth_content,
        "httpResp, err := a.authServiceClient().Do(httpReq)",
        "httpResp, err := doAuthRequestWithRetry(ctx, a.authServiceClient(), httpReq)",
        "Steam auth HTTP client call",
    )

    # JavaSteam/Idle Daddy is the working Android reference: retain Android OS identity
    # and send the full Android CM logon metadata, including a non-zero LoginID.
    logon_content = replace_once(
        logon_content,
        """import (
	"context"
	"errors"
""",
        """import (
	"context"
	cryptorand "crypto/rand"
	"encoding/binary"
	"errors"
""",
        "Android CM LoginID random imports",
    )
    if "LoginID uint32" not in details_content:
        details_content = replace_once(
            details_content,
            "\t// DeviceFriendlyName labels the device in the modern Steam auth session.",
            """	// LoginID is the stable Android client identifier used by Steam CM.
	LoginID uint32

	// DeviceFriendlyName labels the device in the modern Steam auth session.""",
            "Android CM LoginID field",
        )

    logon_content = replace_once(
        logon_content,
        """\tlanguage := "english"
\tprotocolVersion := uint32(MsgClientLogon_CurrentProtocol)
\trememberPassword := details.ShouldRememberPassword
\tlogon := &CMsgClientLogon{
""",
        """\tlanguage := "english"
\tprotocolVersion := uint32(MsgClientLogon_CurrentProtocol)
\tclientPackageVersion := uint32(1771)
\tclientOsTypeValue := int32(-500) // EOSType.AndroidUnknown
\tclientOsType := uint32(clientOsTypeValue)
\tsupportsRateLimitResponse := true
\tloginID := details.LoginID
\tif loginID == 0 {
\t\tvar loginIDBytes [4]byte
\t\tif _, err := cryptorand.Read(loginIDBytes[:]); err != nil {
\t\t\treturn err
\t\t}
\t\tloginID = binary.LittleEndian.Uint32(loginIDBytes[:])
\t\tif loginID == 0 {
\t\t\tloginID = 1
\t\t}
\t}
\tdeprecatedObfuscatedPrivateIP := loginID
\tobfuscatedPrivateIP := &CMsgIPAddress{Ip: &CMsgIPAddress_V4{V4: loginID}}
\tcellID := uint32(0)
\tmachineName := details.DeviceFriendlyName
\tif machineName == "" {
\t\tmachineName = "Chronix Android"
\t}
\t// JavaSteam's Android fallback when no hardware serial is available.
\tmachineID := []byte("JavaSteam-SerialNumber")
\trememberPassword := details.ShouldRememberPassword
\tlogon := &CMsgClientLogon{
""",
        "Android CM logon metadata variables",
    )
    logon_content = replace_once(
        logon_content,
        """\t\tClientLanguage:  &language,
\t\tProtocolVersion: &protocolVersion,
""",
        """\t\tClientLanguage:                    &language,
\t\tProtocolVersion:                   &protocolVersion,
\t\tDeprecatedObfustucatedPrivateIp:   &deprecatedObfuscatedPrivateIP,
\t\tCellId:                            &cellID,
\t\tClientPackageVersion:              &clientPackageVersion,
\t\tClientOsType:                      &clientOsType,
\t\tObfuscatedPrivateIp:               obfuscatedPrivateIP,
\t\tMachineId:                         machineID,
\t\tMachineName:                       &machineName,
\t\tSupportsRateLimitResponse:         &supportsRateLimitResponse,
""",
        "Android CM logon metadata fields",
    )

    # Add optional hooks without changing the existing go-steam public behavior.
    if "OnSteamID func(uint64)" not in details_content:
        details_content = replace_once(
            details_content,
            "\t// ShouldRememberPassword requests a persistent login token.",
            """\t// OnSteamID reports the account identity as soon as Steam creates the auth session.
\t// This allows the host UI to persist the identity before the CM websocket logon.
\tOnSteamID func(uint64)

\t// AuthProgress reports progress signals from Steam Guard polling.
\tAuthProgress func(string)

\t// ShouldRememberPassword requests a persistent login token.""",
            "LogOnDetails authentication callbacks",
        )

    test_source = module_copy / "auth_session_test.go"
    if not test_source.is_file():
        raise SystemExit(f"go-steam auth tests were not found: {test_source}")
    test_source.chmod(test_source.stat().st_mode | 0o200)
    test_content = test_source.read_text(encoding="utf-8")
    if "AndroidUnknown (-500)" not in test_content:
        test_content = replace_once(
            test_content,
            """\tif err := auth.LogOn(context.Background(), &LogOnDetails{
\t\tUsername:    "alice",
\t\tAccessToken: "access-token",
\t}); err != nil {""",
            """\tif err := auth.LogOn(context.Background(), &LogOnDetails{
\t\tUsername:           "alice",
\t\tAccessToken:        "access-token",
\t\tDeviceFriendlyName: "Chronix Android",
\t\tLoginID:            0x12345678,
\t}); err != nil {""",
            "Android CM LoginID deterministic fixture",
        )
        test_content = replace_once(
            test_content,
            """\t\tif body.GetPassword() != "" {
\t\t\tt.Fatalf("password = %q", body.GetPassword())
\t\t}
""",
            """\t\tif body.GetPassword() != "" {
\t\t\tt.Fatalf("password = %q", body.GetPassword())
\t\t}
\t\tif body.GetClientPackageVersion() != 1771 {
\t\t\tt.Fatalf("client package version = %d, want 1771", body.GetClientPackageVersion())
\t\t}
\t\texpectedAndroidOsType := int32(-500)
\t\tif body.GetClientOsType() != uint32(expectedAndroidOsType) {
\t\t\tt.Fatalf("client OS type = %d, want AndroidUnknown (-500)", body.GetClientOsType())
\t\t}
\t\tif !body.GetSupportsRateLimitResponse() {
\t\t\tt.Fatal("supports rate limit response is false")
\t\t}
\t\tif body.ObfuscatedPrivateIp == nil || body.ObfuscatedPrivateIp.GetV4() != 0x12345678 {
\t\t\tt.Fatalf("obfuscated private IP = %#v, want stable LoginID 0x12345678", body.ObfuscatedPrivateIp)
\t\t}
\t\tif body.GetDeprecatedObfustucatedPrivateIp() != 0x12345678 {
\t\t\tt.Fatalf("legacy obfuscated private IP = %08x, want 12345678", body.GetDeprecatedObfustucatedPrivateIp())
\t\t}
\t\tif body.CellId == nil || body.GetCellId() != 0 {
\t\t\tt.Fatalf("cell ID = %#v, want explicitly present zero", body.CellId)
\t\t}
\t\tif body.GetMachineName() != "Chronix Android" {
\t\t\tt.Fatalf("machine name = %q, want Chronix Android", body.GetMachineName())
\t\t}
\t\tif string(body.MachineId) != "JavaSteam-SerialNumber" {
\t\t\tt.Fatalf("machine ID = %q, want JavaSteam Android fallback", string(body.MachineId))
\t\t}
""",
            "Android JavaSteam CM logon metadata assertions",
        )

    if "func TestChronixSetGamesPlayedBuildsClientGamesPlayedMessage" not in test_content:
        test_content += r'''

// TestChronixSetGamesPlayedBuildsClientGamesPlayedMessage verifies the exact
// CM protobuf envelope and AppID values used by the Android idling bridge.
func TestChronixSetGamesPlayedBuildsClientGamesPlayedMessage(t *testing.T) {
	client := &Client{
		events: make(chan any, 1),
		session: &clientSession{
			ctx:       context.Background(),
			conn:      testConnection{},
			writes:    make(chan protocol.IMsg, 1),
			heartbeat: make(chan time.Duration, 1),
		},
	}
	client.GC = newGC(client)
	client.GC.SetGamesPlayed(730, 440)

	select {
	case msg := <-client.session.writes:
		clientMsg, ok := msg.(*protocol.ClientMsgProtobuf)
		if !ok {
			t.Fatalf("message = %T", msg)
		}
		if clientMsg.GetMsgType() != steamlang.EMsg_ClientGamesPlayed {
			t.Fatalf("message type = %v, want ClientGamesPlayed", clientMsg.GetMsgType())
		}
		body, ok := clientMsg.Body.(*steampb.CMsgClientGamesPlayed)
		if !ok {
			t.Fatalf("body = %T", clientMsg.Body)
		}
		games := body.GetGamesPlayed()
		if len(games) != 2 {
			t.Fatalf("games played count = %d, want 2", len(games))
		}
		if games[0].GetGameId() != 730 || games[1].GetGameId() != 440 {
			t.Fatalf("game IDs = %d, %d; want 730, 440", games[0].GetGameId(), games[1].GetGameId())
		}
	default:
		t.Fatal("ClientGamesPlayed message was not queued")
	}
}
'''
    if "func TestAuthSessionPollingRotatesClientIDForRenewedChallenge" not in test_content:
        test_content += r'''

// TestAuthSessionPollingRotatesClientIDForRenewedChallenge verifies that an
// expired Steam Guard push challenge is replaced by the server-provided client ID.
func TestAuthSessionPollingRotatesClientIDForRenewedChallenge(t *testing.T) {
	pollCount := 0
	var steamID uint64
	var progress []string
	server := newAuthServiceTestServer(t, func(t *testing.T, name string, r *http.Request) protobuf.Message {
		switch name {
		case "GetPasswordRSAPublicKey":
			readAuthRequest(t, r, new(unified.CAuthentication_GetPasswordRSAPublicKey_Request))
			return authRSAPublicKeyResponse(t)
		case "BeginAuthSessionViaCredentials":
			readAuthRequest(t, r, new(unified.CAuthentication_BeginAuthSessionViaCredentials_Request))
			return &unified.CAuthentication_BeginAuthSessionViaCredentials_Response{
				ClientId:  uint64Ptr(42),
				RequestId: []byte("guard-request"),
				Steamid:   uint64Ptr(76561198000000000),
				AllowedConfirmations: []*unified.CAuthentication_AllowedConfirmation{
					{ConfirmationType: guardTypePtr(unified.EAuthSessionGuardType_k_EAuthSessionGuardType_DeviceConfirmation)},
				},
			}
		case "PollAuthSessionStatus":
			request := new(unified.CAuthentication_PollAuthSessionStatus_Request)
			readAuthRequest(t, r, request)
			if string(request.GetRequestId()) != "guard-request" {
				t.Fatalf("request id = %q", request.GetRequestId())
			}
			pollCount++
			if pollCount == 1 {
				if request.GetClientId() != 42 {
					t.Fatalf("first client id = %d, want 42", request.GetClientId())
				}
				return &unified.CAuthentication_PollAuthSessionStatus_Response{
					NewClientId:      uint64Ptr(99),
					NewChallengeUrl:  stringPtr("https://steamcommunity.com/guard/new"),
					HadRemoteInteraction: boolPtr(true),
				}
			}
			if request.GetClientId() != 99 {
				t.Fatalf("rotated client id = %d, want 99", request.GetClientId())
			}
			return &unified.CAuthentication_PollAuthSessionStatus_Response{
				RefreshToken: stringPtr("confirmed-refresh-token"),
			}
		default:
			t.Fatalf("unexpected auth method %q", name)
			return nil
		}
	})
	defer server.Close()

	auth := &Auth{
		authServiceBaseURL:      server.URL + "/",
		authServiceHTTPClient: server.Client(),
	}
	token, err := auth.getAccessTokenViaCredentials(context.Background(), &LogOnDetails{
		Username: "alice",
		Password: "password",
		OnSteamID: func(value uint64) {
			steamID = value
		},
		AuthProgress: func(stage string) {
			progress = append(progress, stage)
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if token != "confirmed-refresh-token" {
		t.Fatalf("token = %q", token)
	}
	if steamID != 76561198000000000 {
		t.Fatalf("SteamID callback = %d", steamID)
	}
	if pollCount != 2 {
		t.Fatalf("poll count = %d, want 2", pollCount)
	}
	if len(progress) != 2 ||
		progress[0] != "steam_guard_challenge_renewed" ||
		progress[1] != "steam_guard_remote_interaction" {
		t.Fatalf("progress callbacks = %#v", progress)
	}
}
'''
    test_source.write_text(test_content, encoding="utf-8")

    auth_source.write_text(auth_content, encoding="utf-8")
    details_source.write_text(details_content, encoding="utf-8")
    logon_source.write_text(logon_content, encoding="utf-8")
    subprocess.run(
        [
            "go",
            "mod",
            "edit",
            "-replace=github.com/paralin/go-steam=./.go-steam",
        ],
        cwd=project_root,
        check=True,
    )
    print(
        "Patched go-steam: 480 Steam Guard polls, transient HTTP retries, "
        "challenge client_id rotation, desktop Steam CM metadata, ClientGamesPlayed protobuf coverage, "
        "early SteamID, and Steam Guard progress callbacks."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
