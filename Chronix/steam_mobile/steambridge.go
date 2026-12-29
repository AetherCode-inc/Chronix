// Package steambridge provides a small Java-bindable Steam authentication bridge.
package steambridge

import (
	"context"
	cryptorand "crypto/rand"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/paralin/go-steam"
	"github.com/paralin/go-steam/protocol/protobuf/unified"
	"github.com/paralin/go-steam/protocol/steamlang"
)

// SteamBridge keeps Steam authentication on the Android device. Passwords are
// encrypted with Steam's RSA key by go-steam and are sent directly to Steam.
type SteamBridge struct {
	mu          sync.Mutex
	client      *steam.Client
	cancel      context.CancelFunc
	events      chan string
	guardReplies chan string
	active         bool
	loggedIn       bool
	playingBlocked         bool
	playingBlockedUntil    time.Time
	playingBlockRetryCount int
	playingRefreshRequired bool
	loginID                uint32
}

// steamPresenceLoginGate prevents game status from being sent before Steam has
// completed both CM logon and account initialization.
type steamPresenceLoginGate struct {
	loggedOn           bool
	accountInfoReceived bool
}

func (gate *steamPresenceLoginGate) markLoggedOn() {
	gate.loggedOn = true
}

func (gate *steamPresenceLoginGate) markAccountInfoReceived() {
	gate.accountInfoReceived = true
}

func (gate *steamPresenceLoginGate) ready() bool {
	return gate.loggedOn && gate.accountInfoReceived
}

// NewSteamBridge creates a bridge for one active Android Steam session.
func NewSteamBridge() *SteamBridge {
	return &SteamBridge{
		events:  make(chan string, 128),
		loginID: newSteamLoginID(),
	}
}

func newSteamLoginID() uint32 {
	var raw [4]byte
	if _, err := cryptorand.Read(raw[:]); err == nil {
		if id := binary.LittleEndian.Uint32(raw[:]); id != 0 {
			return id
		}
	}
	fallback := uint32(time.Now().UnixNano())
	if fallback == 0 {
		return 1
	}
	return fallback
}

// StartLogin starts Steam credential authentication asynchronously.
// It returns an empty string on success or an immediate validation error.
func (b *SteamBridge) StartLogin(username, password string, rememberSession bool) string {
	username = strings.TrimSpace(username)
	if username == "" {
		return "Введите логин Steam."
	}
	if strings.TrimSpace(password) == "" {
		return "Введите пароль Steam."
	}
	if len(username) > 256 || len(password) > 512 {
		return "Логин или пароль слишком длинный."
	}
	return b.start(username, password, "", rememberSession)
}

// StartWithToken restores an existing Steam refresh-token session.
func (b *SteamBridge) StartWithToken(username, refreshToken string) string {
	username = strings.TrimSpace(username)
	if username == "" || refreshToken == "" {
		return "Сохранённая сессия Steam неполная."
	}
	if len(username) > 256 || len(refreshToken) > 8192 {
		return "Сохранённая сессия Steam имеет недопустимый размер."
	}
	return b.start(username, "", refreshToken, true)
}

func (b *SteamBridge) start(username, password, refreshToken string, rememberSession bool) string {
	b.mu.Lock()
	if b.active {
		b.mu.Unlock()
		return "Авторизация Steam уже выполняется."
	}
	ctx, cancel := context.WithCancel(context.Background())
	client := steam.NewClient()
	client.ConnectionTimeout = 45 * time.Second
	b.client = client
	b.cancel = cancel
	b.guardReplies = make(chan string, 1)
	b.active = true
	b.loggedIn = false
	// Keep the LoggedInElsewhere cooldown across automatic token reconnects.
	b.playingRefreshRequired = false
	b.drainEventsLocked()
	b.mu.Unlock()

	go b.run(ctx, client, username, password, refreshToken, rememberSession)
	return ""
}

func (b *SteamBridge) run(
	ctx context.Context,
	client *steam.Client,
	username, password, refreshToken string,
	rememberSession bool,
) {
	defer func() {
		client.Disconnect()
		b.mu.Lock()
		if b.client == client {
			b.client = nil
			b.cancel = nil
			b.guardReplies = nil
			b.active = false
			b.loggedIn = false
		}
		b.mu.Unlock()
	}()

	if refreshToken == "" {
		b.emit(map[string]any{
			"type": "status",
			"message": "Получаем защищённую сессию Steam…",
		})
		authCtx, authCancel := context.WithTimeout(ctx, 8*time.Minute)
		details := &steam.LogOnDetails{
			Username:               username,
			Password:               password,
			DeviceFriendlyName:     "Chronix Android",
			ShouldRememberPassword: rememberSession,
			OnSteamID: func(steamID uint64) {
				b.emit(map[string]any{
					"type": "account",
					"steamId": fmt.Sprintf("%d", steamID),
				})
			},
			AuthProgress: func(stage string) {
				switch stage {
				case "steam_guard_challenge_renewed":
					b.emit(map[string]any{
						"type": "mobile_confirmation_required",
						"message": "Steam Guard обновил запрос входа. Проверь Steam Mobile и подтверди актуальный запрос.",
					})
				case "steam_guard_remote_interaction":
					b.emit(map[string]any{
						"type": "status",
						"message": "Steam Guard получил ответ от устройства. Проверяем результат входа…",
					})
				}
			},
		}
		details.ConfirmSteamGuard = func(
			guardCtx context.Context,
			confirmations []steam.SteamGuardConfirmation,
		) (string, unified.EAuthSessionGuardType, error) {
			// Prefer a push approval in Steam Mobile when Steam offers it.
			for _, confirmation := range confirmations {
				switch confirmation.Type {
				case unified.EAuthSessionGuardType_k_EAuthSessionGuardType_DeviceConfirmation,
					unified.EAuthSessionGuardType_k_EAuthSessionGuardType_EmailConfirmation:
					b.emit(map[string]any{
						"type": "mobile_confirmation_required",
						"message": "Запрос отправлен в Steam Guard. Открой Steam Mobile и подтверди вход. Не закрывай Chronix.",
					})
					return "", confirmation.Type, nil
				}
			}

			for _, confirmation := range confirmations {
				switch confirmation.Type {
				case unified.EAuthSessionGuardType_k_EAuthSessionGuardType_EmailCode:
					b.emit(map[string]any{
						"type": "guard_code_required",
						"codeType": "email",
						"email": confirmation.Message,
						"message": "Введи код Steam Guard из письма.",
					})
					code, err := b.waitForGuardCode(guardCtx)
					return code, confirmation.Type, err
				case unified.EAuthSessionGuardType_k_EAuthSessionGuardType_DeviceCode:
					b.emit(map[string]any{
						"type": "guard_code_required",
						"codeType": "device",
						"message": "Введи код из приложения Steam Mobile.",
					})
					code, err := b.waitForGuardCode(guardCtx)
					return code, confirmation.Type, err
				}
			}
			return "", unified.EAuthSessionGuardType_k_EAuthSessionGuardType_None,
				errors.New("Steam предложил неподдерживаемый способ подтверждения Steam Guard.")
		}

		token, err := client.Auth.Authenticate(authCtx, details)
		// Drop references to the plaintext password as soon as the exchange ends.
		details.Password = ""
		password = ""
		authCancel()
		if err != nil {
			b.emit(map[string]any{
				"type": "error",
				"message": friendlyAuthError(err),
			})
			return
		}
		refreshToken = token
		if rememberSession {
			b.emit(map[string]any{
				"type": "token",
				"username": username,
				"refreshToken": refreshToken,
			})
		}
	} else {
		b.emit(map[string]any{
			"type": "status",
			"message": "Восстанавливаем защищённую сессию Steam…",
		})
	}

	if ctx.Err() != nil {
		return
	}

	b.emit(map[string]any{
		"type": "status",
		"message": "Токен получен. Подключаемся к аккаунту Steam…",
	})
	// VPN routes can make one Steam CM WebSocket temporarily unreachable.
	// Retry directory discovery and dialing instead of failing after one selected CM.
	connectCtx, connectCancel := context.WithTimeout(ctx, 210*time.Second)
	_, connectErr := connectSteamWithRetry(connectCtx, client.ConnectContext)
	connectCancel()
	if connectErr != nil {
		if ctx.Err() != nil {
			return
		}
		b.emit(map[string]any{
			"type": "error",
			"message": "Не удалось подключиться к Steam после нескольких попыток. Проверь доступность Steam через текущую сеть или VPN: " + safeError(connectErr),
		})
		return
	}

	if err := client.Auth.LogOn(ctx, &steam.LogOnDetails{
		Username:               username,
		AccessToken:            refreshToken,
		DeviceFriendlyName:     "Chronix Android",
		LoginID:                b.loginID,
		ShouldRememberPassword: rememberSession,
	}); err != nil {
		b.emit(map[string]any{
			"type": "error",
			"message": "Steam не принял авторизацию: " + safeError(err),
		})
		return
	}

	loginTimer := time.NewTimer(75 * time.Second)
	defer loginTimer.Stop()
	loggedIn := false
	loginGate := steamPresenceLoginGate{}
	var steamID uint64

	publishAuthenticated := func() {
		if loggedIn || !loginGate.ready() || steamID == 0 {
			return
		}

		// Match the working Windows client: wait for AccountInfo before
		// publishing Online, then allow the service to submit the AppID list.
		client.Social.SetPersonaState(steamlang.EPersonaState_Online)
		loggedIn = true
		b.mu.Lock()
		if b.client == client {
			b.loggedIn = true
		}
		b.mu.Unlock()
		b.emit(map[string]any{
			"type": "authenticated",
			"steamId": fmt.Sprintf("%d", steamID),
		})
	}

	for {
		select {
		case <-ctx.Done():
			return
		case <-loginTimer.C:
			if !loggedIn {
				b.emit(map[string]any{
					"type": "error",
					"message": "Steam не завершил вход и инициализацию аккаунта за отведённое время. Повтори попытку.",
				})
			}
			return
		case event := <-client.Events():
			switch value := event.(type) {
			case *steam.LoggedOnEvent:
				b.mu.Lock()
				if b.client == client && b.playingBlocked &&
					(b.playingBlockedUntil.IsZero() || !time.Now().Before(b.playingBlockedUntil)) {
					b.playingBlockedUntil = time.Now().Add(b.nextPlayingBlockRetryDelayLocked())
				}
				b.mu.Unlock()
				if !loggedIn {
					// The CM response header carries the authenticated SteamID.
					// ClientSteamId is the ID supplied by the client in the request.
					steamID = client.SteamId().ToUint64()
					if steamID == 0 {
						steamID = value.ClientSteamId.ToUint64()
					}
					if steamID == 0 {
						b.emit(map[string]any{
							"type": "error",
							"message": "Steam принял соединение, но не вернул SteamID аккаунта. Повтори вход.",
						})
						return
					}
					loginGate.markLoggedOn()
					publishAuthenticated()
				}
			case *steam.AccountInfoEvent:
				loginGate.markAccountInfoReceived()
				publishAuthenticated()
			case *steam.LogOnFailedEvent:
				b.emit(map[string]any{
					"type": "error",
					"message": fmt.Sprintf("Steam отклонил вход после получения токена (EResult %v). Повтори вход; при повторе сохрани этот код ошибки.", value.Result),
				})
				return
			case *steam.SteamFailureEvent:
				b.emit(map[string]any{
					"type": "error",
					"message": fmt.Sprintf("Steam временно не может принять вход (%v). Повтори попытку позже.", value.Result),
				})
				return
			case steam.FatalErrorEvent:
				b.emit(map[string]any{
					"type": "error",
					"message": "Соединение со Steam завершилось: " + safeError(value),
				})
				return
			case *steam.DisconnectedEvent:
				if loggedIn {
					b.emit(map[string]any{
						"type": "disconnected",
						"message": "Соединение со Steam было прервано.",
					})
				}
				return
			case *steam.LoggedOffEvent:
				if value.Result == steamlang.EResult_LoggedInElsewhere {
					delay := b.markPlayingBlockedAfterLoggedInElsewhere()
					b.emit(map[string]any{
						"type": "playing_session",
						"blocked": true,
						"reason": "LoggedInElsewhere",
						"retryAfterSeconds": int(delay.Seconds()),
						"message": fmt.Sprintf("Steam сообщил, что аккаунт уже играет на другом устройстве. Chronix повторит попытку через %d сек.", int(delay.Seconds())),
					})
				}
				b.emit(map[string]any{
					"type": "disconnected",
					"message": fmt.Sprintf("Steam завершил сессию (%v).", value.Result),
				})
				return
			case *steam.PlayingSessionStateEvent:
				b.mu.Lock()
				if b.client == client {
					wasBlocked := b.playingBlocked
					b.playingBlocked = value.PlayingBlocked
					b.playingBlockedUntil = time.Time{}
					if !value.PlayingBlocked && wasBlocked {
						b.playingBlockRetryCount = 0
						b.playingRefreshRequired = true
					}
				}
				b.mu.Unlock()
				b.emit(map[string]any{
					"type": "playing_session",
					"blocked": value.PlayingBlocked,
					"playingApp": value.PlayingApp,
				})
			}
		}
	}
}


// connectSteamWithRetry retries Steam directory discovery and CM WebSocket dialing.
// Each ConnectContext call selects a fresh endpoint from the current directory or
// the built-in fallback list. This helps on VPN routes where individual CM nodes
// may be intermittently unavailable.
func connectSteamWithRetry(
	ctx context.Context,
	connect func(context.Context) (string, error),
) (string, error) {
	const maxAttempts = 4
	var lastErr error
	for attempt := 1; attempt <= maxAttempts; attempt++ {
		endpoint, err := connect(ctx)
		if err == nil {
			return endpoint, nil
		}
		lastErr = err
		if ctx.Err() != nil {
			return "", ctx.Err()
		}
		if attempt == maxAttempts {
			break
		}

		timer := time.NewTimer(time.Duration(attempt) * time.Second)
		select {
		case <-ctx.Done():
			if !timer.Stop() {
				select {
				case <-timer.C:
				default:
				}
			}
			return "", ctx.Err()
		case <-timer.C:
		}
	}
	if lastErr == nil {
		lastErr = errors.New("Steam CM connection failed without a network error")
	}
	return "", fmt.Errorf("Steam CM connection failed after %d attempts: %w", maxAttempts, lastErr)
}

func (b *SteamBridge) waitForGuardCode(ctx context.Context) (string, error) {
	b.mu.Lock()
	replies := b.guardReplies
	b.mu.Unlock()
	if replies == nil {
		return "", errors.New("Steam Guard confirmation is no longer active.")
	}
	select {
	case code := <-replies:
		if strings.TrimSpace(code) == "" {
			return "", errors.New("Steam Guard code is empty.")
		}
		return strings.TrimSpace(code), nil
	case <-ctx.Done():
		return "", ctx.Err()
	}
}

// SubmitGuardCode sends a Steam Guard code to the active authentication session.
func (b *SteamBridge) SubmitGuardCode(code string) string {
	code = strings.TrimSpace(code)
	if code == "" || len(code) > 32 {
		return "Код Steam Guard некорректен."
	}
	b.mu.Lock()
	replies := b.guardReplies
	active := b.active
	b.mu.Unlock()
	if !active || replies == nil {
		return "Сейчас Chronix не ожидает код Steam Guard."
	}
	select {
	case replies <- code:
		return ""
	default:
		return "Chronix уже получил код Steam Guard."
	}
}

// PollEvent waits for a bridge event and returns it as JSON. Empty means timeout.
func (b *SteamBridge) PollEvent(timeoutMillis int64) string {
	if timeoutMillis < 0 {
		timeoutMillis = 0
	}
	if timeoutMillis > 5000 {
		timeoutMillis = 5000
	}
	if timeoutMillis == 0 {
		select {
		case event := <-b.events:
			return event
		default:
			return ""
		}
	}
	timer := time.NewTimer(time.Duration(timeoutMillis) * time.Millisecond)
	defer timer.Stop()
	select {
	case event := <-b.events:
		return event
	case <-timer.C:
		return ""
	}
}

// IsRunning reports whether an authentication or reconnect attempt is active.
func (b *SteamBridge) IsRunning() bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.active
}

// IsLoggedIn reports whether Steam accepted the CM login and the connection is active.
func (b *SteamBridge) IsLoggedIn() bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.loggedIn
}

// IsPlayingBlocked reports when another Steam client currently owns the account's
// right to announce a playing session. Chronix waits for the matching unblock event.
func (b *SteamBridge) IsPlayingBlocked() bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.playingBlocked && !b.playingBlockedUntil.IsZero() && !time.Now().Before(b.playingBlockedUntil) {
		b.playingBlocked = false
		b.playingBlockedUntil = time.Time{}
		b.playingRefreshRequired = true
	}
	return b.playingBlocked
}

// nextPlayingBlockRetryDelayLocked returns 30s, 60s, 120s, 240s, then a 5-minute cap.
func (b *SteamBridge) nextPlayingBlockRetryDelayLocked() time.Duration {
	delay := 30 * time.Second
	for attempt := 1; attempt < b.playingBlockRetryCount && delay < 5*time.Minute; attempt++ {
		delay *= 2
	}
	if delay > 5*time.Minute {
		delay = 5 * time.Minute
	}
	return delay
}

func (b *SteamBridge) markPlayingBlockedAfterLoggedInElsewhere() time.Duration {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.playingBlocked = true
	b.playingBlockRetryCount++
	delay := b.nextPlayingBlockRetryDelayLocked()
	b.playingBlockedUntil = time.Now().Add(delay)
	b.playingRefreshRequired = false
	return delay
}

// ConsumePlayingSessionRefresh reports and clears a blocked-to-unblocked transition.
// The Android service uses it so a brief Steam lock is not missed between polls.
func (b *SteamBridge) ConsumePlayingSessionRefresh() bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	required := b.playingRefreshRequired
	b.playingRefreshRequired = false
	return required
}

// SetGamesPlayed sends selected AppIDs through the authenticated Steam connection.
// Steam does not acknowledge that this status was accepted or credited. Steam's
// Game Details privacy and per-game Private flags can hide the visible "In Game"
// state even while playtime is credited; Chronix cannot override those settings.
func (b *SteamBridge) SetGamesPlayed(appIDsJSON string) string {
	appIDs, err := parseGameIDs(appIDsJSON)
	if err != nil {
		return err.Error()
	}

	b.mu.Lock()
	client := b.client
	loggedIn := b.loggedIn
	playingBlocked := b.playingBlocked
	b.mu.Unlock()

	if client == nil || !loggedIn || !client.Connected() {
		return "Нет активного соединения со Steam. Повтори вход и попробуй снова."
	}
	if playingBlocked {
		return "Игровая сессия Steam занята другим клиентом. Chronix возобновит отправку списка, когда Steam освободит сессию."
	}

	client.GC.SetGamesPlayed(appIDs...)
	return ""
}

// EmergencyStop attempts to clear the active-game status and disconnects the
// native Steam session. Steam does not acknowledge that the visible status cleared.
func (b *SteamBridge) EmergencyStop() string {
	b.mu.Lock()
	client := b.client
	loggedIn := b.loggedIn
	b.mu.Unlock()

	if client == nil {
		return "no_session"
	}
	if loggedIn && client.Connected() {
		b.Stop()
		return "clear_submitted"
	}
	b.Stop()
	return "no_session"
}

// Stop cancels authentication or disconnects the active Steam session.
func (b *SteamBridge) Stop() {
	b.mu.Lock()
	cancel := b.cancel
	client := b.client
	wasLoggedIn := b.loggedIn
	playingBlocked := b.playingBlocked
	b.active = false
	b.loggedIn = false
	b.playingBlocked = false
	b.playingBlockedUntil = time.Time{}
	b.playingBlockRetryCount = 0
	b.playingRefreshRequired = false
	b.guardReplies = nil
	b.mu.Unlock()

	// Submit an empty list while the authenticated connection is still open.
	// This is best-effort; Steam does not return a confirmation for this message.
	if client != nil && wasLoggedIn && !playingBlocked && client.Connected() {
		client.GC.SetGamesPlayed()
		time.Sleep(250 * time.Millisecond)
	}
	if cancel != nil {
		cancel()
	}
	if client != nil {
		client.Disconnect()
	}
}

func parseGameIDs(encoded string) ([]uint64, error) {
	var rawIDs []string
	if err := json.Unmarshal([]byte(encoded), &rawIDs); err != nil || rawIDs == nil {
		return nil, errors.New("Список игр имеет неверный формат.")
	}
	if len(rawIDs) > 32 {
		return nil, errors.New("Можно отправить не более 32 AppID за раз.")
	}

	ids := make([]uint64, 0, len(rawIDs))
	seen := make(map[uint64]struct{}, len(rawIDs))
	for _, rawID := range rawIDs {
		id, err := strconv.ParseUint(strings.TrimSpace(rawID), 10, 32)
		if err != nil || id == 0 {
			return nil, errors.New("Каждый Steam AppID должен быть положительным числом.")
		}
		if _, exists := seen[id]; exists {
			continue
		}
		seen[id] = struct{}{}
		ids = append(ids, id)
	}
	return ids, nil
}

func (b *SteamBridge) emit(event map[string]any) {
	encoded, err := json.Marshal(event)
	if err != nil {
		return
	}
	select {
	case b.events <- string(encoded):
	default:
		// A full event queue must not block Steam's authentication callbacks.
	}
}

func (b *SteamBridge) drainEventsLocked() {
	for {
		select {
		case <-b.events:
		default:
			return
		}
	}
}

func safeError(err error) string {
	if err == nil {
		return "неизвестная ошибка"
	}
	message := strings.TrimSpace(err.Error())
	if message == "" {
		return "неизвестная ошибка"
	}
	if len(message) > 240 {
		message = message[:240]
	}
	return message
}

func friendlyAuthError(err error) string {
	var authErr *steam.AuthSessionError
	if errors.As(err, &authErr) {
		switch authErr.State {
		case steam.AuthSessionStateDenied:
			return "Steam отклонил логин или пароль. Проверь данные аккаунта."
		case steam.AuthSessionStateEmailCode:
			return "Steam ожидает код подтверждения из электронной почты."
		case steam.AuthSessionStateDeviceCode:
			return "Steam ожидает код Steam Guard из мобильного приложения."
		case steam.AuthSessionStateManualConfirmation:
			return "Steam не вернул токен после подтверждения за 8 минут. Проверь запрос «Chronix Android» в Steam Mobile и повтори вход."
		case steam.AuthSessionStateTimeout:
			return "Время ожидания Steam Guard истекло за 8 минут. Подтверди запрос «Chronix Android» в Steam Mobile сразу после входа и повтори попытку."
		case steam.AuthSessionStateCanceled:
			if errors.Is(err, context.DeadlineExceeded) {
				return "Steam не вернул токен после подтверждения за 8 минут. Проверь запрос «Chronix Android» в Steam Mobile и повтори вход."
			}
			return "Вход в Steam был отменён."
		case steam.AuthSessionStateAgreement:
			return "Steam требует принять дополнительное соглашение. Заверши действие в Steam и повтори вход."
		}
	}
	return "Не удалось выполнить авторизацию Steam: " + safeError(err)
}
