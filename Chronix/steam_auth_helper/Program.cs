using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using SteamKit2;
using SteamKit2.Authentication;
using SteamKit2.Internal;

namespace Chronix.SteamAuth;

internal static class Program
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
    };

    private static int Main(string[] args)
    {
        try
        {
            return MainAsync(args).GetAwaiter().GetResult();
        }
        catch (Exception)
        {
            Emit(new { status = "error", message = "Chronix не смог выполнить авторизацию Steam. Проверь подключение и повтори попытку." });
            return 1;
        }
    }

    private static async Task<int> MainAsync(string[] args)
    {
        if (!OperatingSystem.IsWindows())
        {
            Emit(new { status = "error", message = "Этот способ авторизации доступен только в Windows-версии Chronix." });
            return 2;
        }

        var command = args.FirstOrDefault()?.ToLowerInvariant();
        switch (command)
        {
            case "login":
                return await LoginAsync();
            case "presence":
                return await RunPresenceAsync();
            case "get-session":
                return GetSession();
            case "validate-session":
                return await ValidateStoredSessionAsync();
            case "save-openid-session":
                return await SaveOpenIdSessionAsync();
            case "get-openid-session":
                return GetOpenIdSession();
            case "logout":
                return Logout();
            default:
                Emit(new { status = "error", message = "Неизвестная команда Chronix Steam Auth." });
                return 2;
        }
    }

    private static async Task<int> LoginAsync()
    {
        var firstLine = await Console.In.ReadLineAsync();
        if (string.IsNullOrWhiteSpace(firstLine))
        {
            Emit(new { status = "error", message = "Не получены данные формы входа." });
            return 2;
        }

        LoginRequest? request;
        try
        {
            request = JsonSerializer.Deserialize<LoginRequest>(firstLine, JsonOptions);
        }
        catch (JsonException)
        {
            Emit(new { status = "error", message = "Не удалось прочитать данные формы входа." });
            return 2;
        }

        if (request is null || string.IsNullOrWhiteSpace(request.Username) || string.IsNullOrEmpty(request.Password))
        {
            Emit(new { status = "error", message = "Введи логин и пароль Steam." });
            return 2;
        }

        // Copy only the values needed for this attempt, then drop references to
        // the deserialized input line and request DTO as early as practical.
        var username = request.Username.Trim();
        var password = request.Password;
        var rememberSession = request.RememberSession;
        var previousSession = ReadStoredSession();
        var previousGuardData = previousSession != null &&
            string.Equals(previousSession.AccountName, username, StringComparison.OrdinalIgnoreCase)
                ? previousSession.GuardData
                : null;
        previousSession = null;
        firstLine = null;
        request = null;

        // The helper never writes credentials or tokens to logs or to the Chronix backend.
        // Keep the previous remembered session until this new sign-in succeeds.
        var authenticator = new JsonLineAuthenticator();
        using var inputStop = new CancellationTokenSource();
        var inputPump = Task.Run(async () => await ReadAdditionalInputAsync(authenticator, inputStop.Token));

        try
        {
            Emit(new { status = "connecting", message = "Подключение к Steam…" });
            using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(5));
            var client = new SteamClient();
            var callbacks = new CallbackManager(client);
            var steamUser = client.GetHandler<SteamUser>()
                ?? throw new InvalidOperationException("Steam user handler is unavailable.");
            using var callbackStop = new CancellationTokenSource();
            var connected = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            var loggedOn = new TaskCompletionSource<SteamUser.LoggedOnCallback>(TaskCreationOptions.RunContinuationsAsynchronously);

            callbacks.Subscribe<SteamClient.ConnectedCallback>(_ => connected.TrySetResult(true));
            callbacks.Subscribe<SteamUser.LoggedOnCallback>(callback => loggedOn.TrySetResult(callback));
            callbacks.Subscribe<SteamClient.DisconnectedCallback>(_ =>
            {
                if (!connected.Task.IsCompleted)
                {
                    connected.TrySetException(new IOException("Steam disconnected before authentication started."));
                }
            });

            var callbackPump = Task.Factory.StartNew(
                () =>
                {
                    while (!callbackStop.IsCancellationRequested)
                    {
                        callbacks.RunWaitCallbacks(TimeSpan.FromMilliseconds(250));
                    }
                },
                callbackStop.Token,
                TaskCreationOptions.LongRunning,
                TaskScheduler.Default);

            try
            {
                client.Connect();
                await connected.Task.WaitAsync(TimeSpan.FromSeconds(35), timeout.Token);

                var session = await client.Authentication.BeginAuthSessionViaCredentialsAsync(new AuthSessionDetails
                {
                    Username = username,
                    Password = password,
                    DeviceFriendlyName = $"Chronix on {Environment.MachineName}",
                    IsPersistentSession = rememberSession,
                    GuardData = previousGuardData,
                    Authenticator = authenticator,
                }).WaitAsync(timeout.Token);
                // SteamKit2 has completed the credential submission step. Strings
                // are immutable in .NET, so this drops our reference but cannot
                // guarantee immediate erasure of the old managed heap contents.
                password = string.Empty;

                Emit(new { status = "auth_started", message = "Запрос входа отправлен в Steam." });
                var result = await session.PollingWaitForResultAsync(timeout.Token);

                var steamId = session.SteamID.ConvertToUInt64().ToString();
                var accountName = string.IsNullOrWhiteSpace(result.AccountName)
                    ? username
                    : result.AccountName;

                // Complete a Steam network logon with the returned refresh token.
                // This confirms that the token can actually establish a SteamKit session.
                if (string.IsNullOrWhiteSpace(result.RefreshToken))
                {
                    Emit(new { status = "error", message = "Steam не вернул токен сессии. Повтори вход." });
                    return 1;
                }

                steamUser.LogOn(new SteamUser.LogOnDetails
                {
                    Username = accountName,
                    AccessToken = result.RefreshToken,
                    ShouldRememberPassword = rememberSession,
                });

                var loggedOnResult = await loggedOn.Task.WaitAsync(TimeSpan.FromSeconds(35), timeout.Token);
                if (loggedOnResult.Result != EResult.OK)
                {
                    Emit(new
                    {
                        status = "error",
                        message = $"Steam подтвердил пароль, но отклонил вход в сетевую сессию ({loggedOnResult.Result}). Повтори вход позже.",
                    });
                    return 1;
                }

                // A successful credential login replaces any previously remembered OpenID login.
                DeleteStoredOpenIdSession();

                if (rememberSession)
                {
                    SaveStoredSession(new StoredSession(
                        accountName,
                        steamId,
                        result.RefreshToken,
                        result.NewGuardData ?? previousGuardData,
                        DateTimeOffset.UtcNow));
                }
                else
                {
                    DeleteStoredSession();
                }

                Emit(new
                {
                    status = "success",
                    steamId,
                    accountName,
                    remembered = rememberSession,
                    networkSessionVerified = true,
                });
                return 0;
            }
            finally
            {
                callbackStop.Cancel();
                try { client.Disconnect(); } catch { /* best-effort cleanup */ }
                try { await callbackPump.WaitAsync(TimeSpan.FromSeconds(2)); } catch { /* best-effort cleanup */ }
            }
        }
        catch (AuthenticationException ex)
        {
            var message = ex.Result switch
            {
                EResult.InvalidPassword => "Неверный логин или пароль Steam.",
                EResult.RateLimitExceeded => "Steam временно ограничил попытки входа. Попробуй позже.",
                EResult.ServiceUnavailable => "Сервис авторизации Steam временно недоступен.",
                EResult.AccountLoginDeniedNeedTwoFactor => "Steam требует подтверждение Steam Guard.",
                _ => "Steam не завершил авторизацию. Проверь данные и попробуй ещё раз.",
            };
            Emit(new { status = "error", message });
            return 1;
        }
        catch (OperationCanceledException)
        {
            Emit(new { status = "error", message = "Время ожидания Steam истекло. Попробуй войти ещё раз." });
            return 1;
        }
        catch (Exception)
        {
            Emit(new { status = "error", message = "Не удалось войти в Steam. Проверь подключение, логин, пароль и подтверждение Steam Guard." });
            return 1;
        }
        finally
        {
            password = string.Empty;
            inputStop.Cancel();
            authenticator.CancelPendingCode();
            _ = inputPump;
        }
    }

    private static async Task ReadAdditionalInputAsync(JsonLineAuthenticator authenticator, CancellationToken cancellationToken)
    {
        while (!cancellationToken.IsCancellationRequested)
        {
            string? line;
            try
            {
                line = await Console.In.ReadLineAsync();
            }
            catch
            {
                return;
            }

            if (line is null) return;
            try
            {
                using var document = JsonDocument.Parse(line);
                var root = document.RootElement;
                if (!root.TryGetProperty("type", out var typeElement)) continue;
                var type = typeElement.GetString();
                if (type == "guard_code" && root.TryGetProperty("code", out var codeElement))
                {
                    var code = codeElement.GetString() ?? string.Empty;
                    authenticator.SubmitCode(code);
                    code = string.Empty;
                }
                else if (type == "cancel")
                {
                    authenticator.CancelPendingCode();
                }
                line = null;
            }
            catch (JsonException)
            {
                // Ignore malformed IPC messages. Never echo input to stdout.
            }
        }
    }

    private static int GetSession()
    {
        var session = ReadStoredSession();
        if (session is null)
        {
            Emit(new { status = "none" });
            return 0;
        }

        Emit(new
        {
            status = "success",
            steamId = session.SteamId,
            accountName = session.AccountName,
            savedAtUtc = session.SavedAtUtc,
        });
        return 0;
    }

    private static async Task<int> ValidateStoredSessionAsync()
    {
        var saved = ReadStoredSession();
        if (saved is null)
        {
            Emit(new { status = "none" });
            return 0;
        }

        try
        {
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(45));
            var client = new SteamClient();
            var callbacks = new CallbackManager(client);
            var steamUser = client.GetHandler<SteamUser>()
                ?? throw new InvalidOperationException("Steam user handler is unavailable.");
            using var callbackStop = new CancellationTokenSource();
            var connected = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            var loggedOn = new TaskCompletionSource<SteamUser.LoggedOnCallback>(TaskCreationOptions.RunContinuationsAsynchronously);

            callbacks.Subscribe<SteamClient.ConnectedCallback>(_ => connected.TrySetResult(true));
            callbacks.Subscribe<SteamClient.DisconnectedCallback>(_ =>
            {
                if (!connected.Task.IsCompleted)
                {
                    connected.TrySetException(new IOException("Steam disconnected before session validation."));
                }
            });
            callbacks.Subscribe<SteamUser.LoggedOnCallback>(callback => loggedOn.TrySetResult(callback));

            var callbackPump = Task.Factory.StartNew(
                () =>
                {
                    while (!callbackStop.IsCancellationRequested)
                    {
                        callbacks.RunWaitCallbacks(TimeSpan.FromMilliseconds(250));
                    }
                },
                callbackStop.Token,
                TaskCreationOptions.LongRunning,
                TaskScheduler.Default);

            try
            {
                client.Connect();
                await connected.Task.WaitAsync(TimeSpan.FromSeconds(12), timeout.Token);
                steamUser.LogOn(new SteamUser.LogOnDetails
                {
                    Username = saved.AccountName,
                    AccessToken = saved.RefreshToken,
                    ShouldRememberPassword = true,
                });

                var result = await loggedOn.Task.WaitAsync(TimeSpan.FromSeconds(15), timeout.Token);
                if (result.Result == EResult.OK)
                {
                    Emit(new { status = "success", steamId = saved.SteamId, accountName = saved.AccountName });
                    return 0;
                }

                var resultName = result.Result.ToString();
                if (resultName is "InvalidPassword" or "AccessDenied" or "Expired" or
                    "AccountDisabled" or "AccountNotFound" or "AccountLogonDenied" or
                    "AccountLoginDeniedNeedTwoFactor")
                {
                    DeleteStoredSession();
                    Emit(new { status = "none" });
                    return 0;
                }

                // A temporary Steam response must not erase a possibly valid session.
                Emit(new { status = "unverified", steamId = saved.SteamId, accountName = saved.AccountName });
                return 0;
            }
            finally
            {
                callbackStop.Cancel();
                try { client.Disconnect(); } catch { /* best-effort cleanup */ }
                try { await callbackPump.WaitAsync(TimeSpan.FromSeconds(2)); } catch { /* best-effort cleanup */ }
            }
        }
        catch (Exception)
        {
            // Offline/network failures are not proof that Steam revoked the token.
            Emit(new { status = "unverified", steamId = saved.SteamId, accountName = saved.AccountName });
            return 0;
        }
    }


    /// <summary>
    /// Maintains a Steam CM session and reports selected AppIDs through the
    /// ClientGamesPlayed message. This does not start or install local games.
    /// </summary>
    private static async Task<int> RunPresenceAsync()
    {
        var saved = ReadStoredSession();
        if (saved is null)
        {
            Emit(new
            {
                status = "error",
                message = "Для этого режима нужен вход по логину с включённой настройкой «Запомнить сессию на этом устройстве». Вход через OpenID не предоставляет Steam CM-токен.",
            });
            return 1;
        }

        var client = new SteamClient();
        var callbacks = new CallbackManager(client);
        var steamUser = client.GetHandler<SteamUser>()
            ?? throw new InvalidOperationException("Steam user handler is unavailable.");
        var steamFriends = client.GetHandler<SteamFriends>()
            ?? throw new InvalidOperationException("Steam friends handler is unavailable.");
        using var callbackStop = new CancellationTokenSource();
        var connected = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var loggedOn = new TaskCompletionSource<SteamUser.LoggedOnCallback>(TaskCreationOptions.RunContinuationsAsynchronously);
        var accountInfoReceived = new TaskCompletionSource<SteamUser.AccountInfoCallback>(TaskCreationOptions.RunContinuationsAsynchronously);
        var gamesLock = new object();
        var activeAppIds = new SortedSet<uint>();
        var playingBlocked = false;
        var closing = false;

        void SendGamesPlayed(uint[] ids, int requestId, string status)
        {
            var gamesPlayed = new ClientMsgProtobuf<CMsgClientGamesPlayed>(
                EMsg.ClientGamesPlayed);
            foreach (var appId in ids)
            {
                gamesPlayed.Body.games_played.Add(new CMsgClientGamesPlayed.GamePlayed
                {
                    game_id = new GameID(appId),
                });
            }

            client.Send(gamesPlayed);
            Emit(new { status, requestId, appIds = ids });
        }

        callbacks.Subscribe<SteamClient.ConnectedCallback>(_ => connected.TrySetResult(true));
        callbacks.Subscribe<SteamUser.AccountInfoCallback>(callback => accountInfoReceived.TrySetResult(callback));
        callbacks.Subscribe<SteamUser.PlayingSessionStateCallback>(callback =>
        {
            uint[] resumeIds;
            lock (gamesLock)
            {
                var wasBlocked = playingBlocked;
                playingBlocked = callback.PlayingBlocked;
                resumeIds = wasBlocked && !playingBlocked ? activeAppIds.ToArray() : Array.Empty<uint>();
            }

            // Steam sends this callback when another client acquires or releases
            // the account's playing session. Never send ClientGamesPlayed while
            // blocked: Steam may log this connection off with LoggedInElsewhere.
            if (resumeIds.Length > 0)
            {
                try
                {
                    SendGamesPlayed(resumeIds, 0, "games_resumed");
                }
                catch
                {
                    Emit(new { status = "error", message = "Не удалось возобновить список активных игр после разблокировки Steam." });
                }
            }
        });
        callbacks.Subscribe<SteamClient.DisconnectedCallback>(_ =>
        {
            if (!connected.Task.IsCompleted)
            {
                connected.TrySetException(new IOException("Steam disconnected before the presence session connected."));
            }
            else if (!closing)
            {
                if (loggedOn.Task.IsCompletedSuccessfully)
                {
                    Emit(new { status = "disconnected", message = "Соединение со Steam было прервано. Повтори запуск активного списка." });
                }
                else
                {
                    loggedOn.TrySetException(new IOException("Steam disconnected during background login."));
                }
                Environment.Exit(3);
            }
        });
        callbacks.Subscribe<SteamUser.LoggedOnCallback>(callback => loggedOn.TrySetResult(callback));

        var callbackPump = Task.Factory.StartNew(
            () =>
            {
                while (!callbackStop.IsCancellationRequested)
                {
                    callbacks.RunWaitCallbacks(TimeSpan.FromMilliseconds(250));
                }
            },
            callbackStop.Token,
            TaskCreationOptions.LongRunning,
            TaskScheduler.Default);

        try
        {
            client.Connect();
            await connected.Task.WaitAsync(TimeSpan.FromSeconds(30));

            steamUser.LogOn(new SteamUser.LogOnDetails
            {
                Username = saved.AccountName,
                AccessToken = saved.RefreshToken,
                ShouldRememberPassword = true,
            });

            var loginResult = await loggedOn.Task.WaitAsync(TimeSpan.FromSeconds(30));
            if (loginResult.Result != EResult.OK)
            {
                Emit(new
                {
                    status = "error",
                    message = $"Steam не разрешил открыть фоновую сессию ({loginResult.Result}). Проверь, не используется ли аккаунт в другой сессии Steam.",
                });
                return 1;
            }

            // Idle Daddy does this after Steam initializes the local account:
            // explicitly publish Online presence before submitting any game status.
            // Steam's Game Details privacy setting can still hide in-game activity.
            await accountInfoReceived.Task.WaitAsync(TimeSpan.FromSeconds(20));
            steamFriends.SetPersonaState(EPersonaState.Online);

            Emit(new
            {
                status = "ready",
                steamId = saved.SteamId,
                personaState = "online",
            });

            while (true)
            {
                var line = await Console.In.ReadLineAsync();
                if (line is null) break;

                try
                {
                    using var document = JsonDocument.Parse(line);
                    var root = document.RootElement;
                    if (root.TryGetProperty("command", out var commandElement) &&
                        string.Equals(commandElement.GetString(), "exit", StringComparison.OrdinalIgnoreCase))
                    {
                        break;
                    }

                    if (!root.TryGetProperty("appIds", out var appIdsElement) || appIdsElement.ValueKind != JsonValueKind.Array)
                    {
                        Emit(new { status = "error", message = "Некорректный список Steam AppID." });
                        continue;
                    }

                    var appIds = new SortedSet<uint>();
                    foreach (var item in appIdsElement.EnumerateArray())
                    {
                        if (!item.TryGetUInt32(out var appId) || appId == 0)
                        {
                            throw new JsonException("Invalid Steam AppID.");
                        }
                        appIds.Add(appId);
                        if (appIds.Count > 64)
                        {
                            throw new JsonException("Too many AppIDs in one request.");
                        }
                    }

                    var requestId = root.TryGetProperty("requestId", out var requestIdElement) &&
                                    requestIdElement.TryGetInt32(out var parsedRequestId)
                        ? parsedRequestId
                        : 0;
                    var ids = appIds.ToArray();
                    bool blocked;
                    lock (gamesLock)
                    {
                        activeAppIds = new SortedSet<uint>(appIds);
                        blocked = playingBlocked;
                    }

                    if (blocked)
                    {
                        // Remember the complete list. The callback above re-submits
                        // it as soon as Steam reports that the playing session is free.
                        Emit(new { status = "games_waiting", requestId, appIds = ids });
                    }
                    else
                    {
                        SendGamesPlayed(ids, requestId, "games_sent");
                    }
                }
                catch (JsonException)
                {
                    Emit(new { status = "error", message = "Некорректные данные списка игр." });
                }
                catch (Exception)
                {
                    Emit(new { status = "error", message = "Не удалось обновить список активных игр в Steam." });
                }
            }

            return 0;
        }
        catch (TimeoutException)
        {
            Emit(new { status = "error", message = "Истекло время подключения к Steam. Повтори попытку." });
            return 1;
        }
        catch (Exception)
        {
            Emit(new { status = "error", message = "Не удалось открыть фоновую сессию Steam. Проверь подключение и авторизацию." });
            return 1;
        }
        finally
        {
            // Clear the reported games before the helper disconnects.
            try
            {
                bool mayClear;
                lock (gamesLock) mayClear = !playingBlocked;
                if (client.IsConnected && mayClear)
                {
                    var clearGames = new ClientMsgProtobuf<CMsgClientGamesPlayed>(
                        EMsg.ClientGamesPlayed);
                    client.Send(clearGames);
                    await Task.Delay(250);
                }
            }
            catch
            {
                // Best-effort status clear on shutdown.
            }

            closing = true;
            callbackStop.Cancel();
            try { client.Disconnect(); } catch { /* best-effort cleanup */ }
            try { await callbackPump.WaitAsync(TimeSpan.FromSeconds(2)); } catch { /* best-effort cleanup */ }
        }
    }

    private static async Task<int> SaveOpenIdSessionAsync()
    {
        var firstLine = await Console.In.ReadLineAsync();
        if (string.IsNullOrWhiteSpace(firstLine))
        {
            Emit(new { status = "error", message = "No OpenID session data was provided." });
            return 2;
        }

        OpenIdSessionRequest? request;
        try
        {
            request = JsonSerializer.Deserialize<OpenIdSessionRequest>(firstLine, JsonOptions);
        }
        catch (JsonException)
        {
            Emit(new { status = "error", message = "Could not read the OpenID session data." });
            return 2;
        }

        if (request is null || string.IsNullOrWhiteSpace(request.SteamId) || string.IsNullOrWhiteSpace(request.Token))
        {
            Emit(new { status = "error", message = "The OpenID session data is incomplete." });
            return 2;
        }

        var steamId = request.SteamId;
        var token = request.Token;
        request = null;
        firstLine = null;

        try
        {
            // Replace the other auth method only after the new OpenID session is valid.
            DeleteStoredSession();
            SaveStoredOpenIdSession(new StoredOpenIdSession(steamId, token, DateTimeOffset.UtcNow));
            Emit(new { status = "success" });
            return 0;
        }
        finally
        {
            token = string.Empty;
        }
    }

    private static int GetOpenIdSession()
    {
        var session = ReadStoredOpenIdSession();
        if (session is null || IsJwtExpired(session.Token))
        {
            DeleteStoredOpenIdSession();
            Emit(new { status = "none" });
            return 0;
        }

        Emit(new
        {
            status = "success",
            steamId = session.SteamId,
            token = session.Token,
            savedAtUtc = session.SavedAtUtc,
        });
        return 0;
    }

    private static int Logout()
    {
        DeleteStoredSession();
        DeleteStoredOpenIdSession();
        Emit(new { status = "success" });
        return 0;
    }

    private static void SaveStoredSession(StoredSession session)
    {
        byte[]? plain = null;
        byte[]? entropy = null;
        byte[]? protectedBytes = null;
        var path = SessionPath;
        var temporaryPath = path + ".tmp";
        try
        {
            plain = JsonSerializer.SerializeToUtf8Bytes(session, JsonOptions);
            entropy = Encoding.UTF8.GetBytes("Chronix.SteamAuth.v1");
            protectedBytes = ProtectedData.Protect(plain, entropy, DataProtectionScope.CurrentUser);
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllBytes(temporaryPath, protectedBytes);
            File.Move(temporaryPath, path, overwrite: true);
        }
        catch
        {
            try { if (File.Exists(temporaryPath)) File.Delete(temporaryPath); } catch { }
            throw;
        }
        finally
        {
            if (plain is not null) CryptographicOperations.ZeroMemory(plain);
            if (entropy is not null) CryptographicOperations.ZeroMemory(entropy);
            if (protectedBytes is not null) CryptographicOperations.ZeroMemory(protectedBytes);
        }
    }

    private static StoredSession? ReadStoredSession()
    {
        var path = SessionPath;
        if (!File.Exists(path)) return null;

        byte[]? protectedBytes = null;
        byte[]? entropy = null;
        byte[]? plain = null;
        try
        {
            protectedBytes = File.ReadAllBytes(path);
            entropy = Encoding.UTF8.GetBytes("Chronix.SteamAuth.v1");
            plain = ProtectedData.Unprotect(protectedBytes, entropy, DataProtectionScope.CurrentUser);
            return JsonSerializer.Deserialize<StoredSession>(plain, JsonOptions);
        }
        catch
        {
            DeleteStoredSession();
            return null;
        }
        finally
        {
            if (plain is not null) CryptographicOperations.ZeroMemory(plain);
            if (entropy is not null) CryptographicOperations.ZeroMemory(entropy);
            if (protectedBytes is not null) CryptographicOperations.ZeroMemory(protectedBytes);
        }
    }

    private static bool IsJwtExpired(string token)
    {
        try
        {
            var segments = token.Split('.');
            if (segments.Length != 3) return true;
            var payload = segments[1].Replace('-', '+').Replace('_', '/');
            payload = payload.PadRight(payload.Length + ((4 - payload.Length % 4) % 4), '=');
            var bytes = Convert.FromBase64String(payload);
            using var document = JsonDocument.Parse(bytes);
            if (!document.RootElement.TryGetProperty("exp", out var expElement)) return true;
            var expiry = DateTimeOffset.FromUnixTimeSeconds(expElement.GetInt64());
            return expiry <= DateTimeOffset.UtcNow;
        }
        catch
        {
            return true;
        }
    }

    private static void SaveStoredOpenIdSession(StoredOpenIdSession session)
    {
        byte[]? plain = null;
        byte[]? entropy = null;
        byte[]? protectedBytes = null;
        var path = OpenIdSessionPath;
        var temporaryPath = path + ".tmp";
        try
        {
            plain = JsonSerializer.SerializeToUtf8Bytes(session, JsonOptions);
            entropy = Encoding.UTF8.GetBytes("Chronix.OpenIdSession.v1");
            protectedBytes = ProtectedData.Protect(plain, entropy, DataProtectionScope.CurrentUser);
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllBytes(temporaryPath, protectedBytes);
            File.Move(temporaryPath, path, overwrite: true);
        }
        catch
        {
            try { if (File.Exists(temporaryPath)) File.Delete(temporaryPath); } catch { }
            throw;
        }
        finally
        {
            if (plain is not null) CryptographicOperations.ZeroMemory(plain);
            if (entropy is not null) CryptographicOperations.ZeroMemory(entropy);
            if (protectedBytes is not null) CryptographicOperations.ZeroMemory(protectedBytes);
        }
    }

    private static StoredOpenIdSession? ReadStoredOpenIdSession()
    {
        var path = OpenIdSessionPath;
        if (!File.Exists(path)) return null;

        byte[]? protectedBytes = null;
        byte[]? entropy = null;
        byte[]? plain = null;
        try
        {
            protectedBytes = File.ReadAllBytes(path);
            entropy = Encoding.UTF8.GetBytes("Chronix.OpenIdSession.v1");
            plain = ProtectedData.Unprotect(protectedBytes, entropy, DataProtectionScope.CurrentUser);
            return JsonSerializer.Deserialize<StoredOpenIdSession>(plain, JsonOptions);
        }
        catch
        {
            DeleteStoredOpenIdSession();
            return null;
        }
        finally
        {
            if (plain is not null) CryptographicOperations.ZeroMemory(plain);
            if (entropy is not null) CryptographicOperations.ZeroMemory(entropy);
            if (protectedBytes is not null) CryptographicOperations.ZeroMemory(protectedBytes);
        }
    }

    private static void DeleteStoredOpenIdSession()
    {
        try
        {
            if (File.Exists(OpenIdSessionPath)) File.Delete(OpenIdSessionPath);
            var temp = OpenIdSessionPath + ".tmp";
            if (File.Exists(temp)) File.Delete(temp);
        }
        catch
        {
            // Best-effort cleanup; the app state is still cleared below.
        }
    }

    private static void DeleteStoredSession()
    {
        try
        {
            if (File.Exists(SessionPath)) File.Delete(SessionPath);
            var temp = SessionPath + ".tmp";
            if (File.Exists(temp)) File.Delete(temp);
        }
        catch
        {
            // Best-effort cleanup; the session is still cleared from the app UI.
        }
    }

    // Keep the protected session alongside the portable Chronix helper. Removing
    // the extracted Chronix folder therefore also removes the remembered session.
    private static string SessionPath => Path.Combine(
        AppContext.BaseDirectory,
        "steam-session.bin");

    private static string OpenIdSessionPath => Path.Combine(
        AppContext.BaseDirectory,
        "openid-session.bin");

    private static void Emit(object payload)
    {
        Console.Out.WriteLine(JsonSerializer.Serialize(payload, JsonOptions));
        Console.Out.Flush();
    }

    private sealed record LoginRequest(string Username, string Password, bool RememberSession);
    private sealed record OpenIdSessionRequest(string SteamId, string Token);
    private sealed record StoredOpenIdSession(string SteamId, string Token, DateTimeOffset SavedAtUtc);
    private sealed record StoredSession(
        string AccountName,
        string SteamId,
        string RefreshToken,
        string? GuardData,
        DateTimeOffset SavedAtUtc);

    private sealed class JsonLineAuthenticator : IAuthenticator
    {
        private readonly object _gate = new();
        private TaskCompletionSource<string>? _pendingCode;

        public Task<string> GetDeviceCodeAsync(bool previousCodeWasIncorrect) =>
            RequestCodeAsync("device", string.Empty, previousCodeWasIncorrect);

        public Task<string> GetEmailCodeAsync(string email, bool previousCodeWasIncorrect) =>
            RequestCodeAsync("email", email, previousCodeWasIncorrect);

        public Task<bool> AcceptDeviceConfirmationAsync()
        {
            Emit(new
            {
                status = "waiting_for_confirmation",
                message = "Открой Steam Mobile и подтверди запрос входа. Chronix запросил постоянную сессию для этого устройства.",
            });
            // SteamKit2 now polls Steam until the user approves the mobile prompt.
            return Task.FromResult(true);
        }

        private Task<string> RequestCodeAsync(string codeType, string email, bool previousCodeWasIncorrect)
        {
            var completion = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
            lock (_gate)
            {
                _pendingCode = completion;
            }

            Emit(new
            {
                status = "code_required",
                codeType,
                email,
                previousCodeWasIncorrect,
            });
            return completion.Task.WaitAsync(TimeSpan.FromMinutes(3));
        }

        public void SubmitCode(string code)
        {
            TaskCompletionSource<string>? pending;
            lock (_gate)
            {
                pending = _pendingCode;
                _pendingCode = null;
            }
            if (string.IsNullOrWhiteSpace(code))
            {
                pending?.TrySetException(new InvalidOperationException("Steam Guard code is empty."));
            }
            else
            {
                pending?.TrySetResult(code.Trim());
            }
        }

        public void CancelPendingCode()
        {
            TaskCompletionSource<string>? pending;
            lock (_gate)
            {
                pending = _pendingCode;
                _pendingCode = null;
            }
            pending?.TrySetCanceled();
        }
    }
}
