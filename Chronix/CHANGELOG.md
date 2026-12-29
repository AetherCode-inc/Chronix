# Changelog

## v1.20 Release — Android CM desktop-profile compatibility (2026-12-29)

- Align the Android CM logon OS field with the known-working Chronix SteamKit2 client profile: `EOSType.Windows10 (16)`.
- Keep the Android token-authentication flow, JavaSteam-compatible Android session metadata, and selected-AppID `ClientGamesPlayed` payload unchanged.
- Add a regression assertion for the CM OS field. Windows helper source and Windows release assets remain untouched.
- This verifies the outgoing logon/protobuf data and Android build; Steam does not provide an acknowledgement that playtime was credited.

## v1.10 Release — Android Steam CM logon parity (2026-12-29)

- Restore EOSType.AndroidUnknown (-500), matching the working JavaSteam/Idle Daddy Android client.
- Complete the Android CMsgClientLogon profile with a non-zero LoginID in both obfuscated-private-IP fields, cell_id, machine_name, and JavaSteam's Android machine-ID fallback, in addition to package version 1771 and rate-limit response support.
- Handle Steam EResult LoggedInElsewhere as an active playing-session conflict and apply an increasing retry cooldown instead of reconnecting and resubmitting immediately.
- Preserve the authenticated-session gate, ClientGamesPlayed AppID payload, foreground-service behavior, and stop-time notification. Windows application/helper sources and Windows release assets remain unchanged.

## v1.00 Release — Android playtime session and notification fixes (2026-12-29)

- Match Steam CM logon metadata used by SteamKit2: identify the Android client OS, include client package version 1771, and advertise rate-limit response support.
- Add Go regression coverage for Android CM logon metadata and the exact ClientGamesPlayed protobuf message containing selected AppIDs.
- Re-submit the active Android AppID list every 60 seconds while Steam remains authenticated, and log reconnect/status-submission failures for diagnosis.
- Remove the visible “Chronix работает в фоне” text from the mandatory Android foreground-service notification; keep only the minimal Chronix notification required by Android while farming is active.
- Change the separate stop notification to “Накрутка остановилась в HH:mm”, using the device's local time; enable stop notifications by default and request notification permission when starting a session.
- Keep Windows source, SteamKit2 helper, and Windows release assets unchanged.


## v0.90 Beta — Android Steam presence initialization (2026-12-29)

- Add a persistent sign-in hint recommending that users disable VPN when Steam login fails.
- Wait for both Steam CM logon and the native AccountInfo event before marking the Android session ready, publishing Online presence, or allowing the active AppID list to be submitted.
- Match the Android presence initialization order to the Windows SteamKit2 helper and add a Go regression test for both event arrival orders.
- Keep the Windows application source, SteamKit2 helper, and Windows release assets unchanged.


## v0.80 Beta — Android Steam Guard recovery and in-app updates (2026-12-29)

- Add an in-app Android update checker that discovers newer Beta/stable APKs from GitHub Releases, downloads them into the app cache, verifies the published SHA-256 digest when available, and hands installation to Android's system package installer after explicit user permission.
- Restore a remembered Android Steam account from local secure storage without blocking app startup on a network login attempt; reconnect only when the user starts a session or an active background service needs recovery.
- Preserve the remembered refresh token when Steam is temporarily unavailable instead of clearing it during startup.
- Serialize native Steam authentication events so account identity and refresh-token storage complete before the sign-in UI is released.
- Capture the SteamID from the modern Steam auth session before CM logon, so a valid confirmed account can be restored even if the subsequent CM connection is delayed.
- Track Steam Guard challenge rotation and remote interaction; update the active client ID during polling and give the Android progress dialog explicit request-sent and response-received states.
- Keep Windows source, SteamKit2 helper, and Windows release assets unchanged.

## v0.70 Beta — Android Steam sign-in network resilience (2026-12-29)

- Improve Android Steam Guard sign-in reliability with bounded per-request timeouts and retries for transient Steam authentication API network/server failures.
- Retry Steam CM WebSocket connection and directory discovery up to four times with backoff, covering VPN routes where an individual CM endpoint is temporarily unreachable.
- Preserve the existing Android login UI, Steam Guard workflow, remembered-session storage and background service.
- Keep Windows application source and release package unchanged; this is an Android-only release.

## v0.60 Beta — Steam session lock handling, local game names and agreement (2026-12-28)

- Add Russian and English End User License Agreements accessible at the bottom of both Windows and Android sign-in cards.
- Rewrite the agreement to describe the actual authentication/data flows and local-only game-library storage; remove any claim that VAC or account restrictions cannot occur.
- Fetch public Steam Store game names by AppID after a game is added. Store the returned title locally; custom display names continue to override it.
- Track Steam's PlayingSessionState / PlayingBlocked callback on Android and Windows. Do not send ClientGamesPlayed while another Steam client owns the playing session; retain the complete selected AppID set and resume it when Steam reports the session is free.
- Make the Android foreground service the sole owner of Android game-status submission, avoiding duplicate status sends from Flutter.
- Show a stable foreground notification with elapsed Chronix background-session duration and correct Russian hour grammar; checkpoint elapsed time and avoid counting time across device reboots.
- Keep the existing game list and selection local to each device. There is still no cross-device library sync.
- All selected AppIDs continue to be submitted together in one ClientGamesPlayed message; Steam does not provide confirmation that every AppID received playtime credit.


## v0.50 Beta — Android message cleanup (2026-12-28)

- Keep Android's existing layout and controls unchanged.
- Remove transient success, progress, game-status, connection, stop, and limit messages from the Android screen.
- Keep one visible error message for Steam authorization failures, including incomplete credentials and rejected Steam Guard/login attempts.
- Replace changing Android foreground notification text with one stable “Chronix работает в фоне” notification while the service is active.
- Preserve the optional system notification when the user explicitly enables “Notify when activity stops”.
- Keep the Steam presence protocol unchanged: the client continues to submit selected AppIDs and publish Online persona.
- Document that Steam's Game Details privacy and per-game Private setting control whether other users can see the “In Game” status.
- Steam does not provide Chronix with confirmation that playtime was credited.


## v0.40 Beta — Persistent Android Steam session (2026-12-28)

- Keep the existing Flutter interface and Start/Stop workflow unchanged.
- Start the Android foreground service immediately from the Start action, before Steam connection checks and game-status submission.
- Replace the six-hour-limited `dataSync` foreground service with `specialUse`, with an explicit service-purpose declaration.
- Keep the Android Steam bridge alive when the Flutter Activity is destroyed; closing the UI no longer triggers Emergency Stop during an active farming session.
- Persist active AppIDs and an encrypted copy of the remembered Steam refresh token using Android Keystore, allowing the sticky foreground service to reconnect after process recreation.
- Monitor Steam connectivity in the native service, retry with bounded exponential backoff, and re-submit active AppIDs after reconnection.
- Restore active AppIDs and the local statistics session when the app is opened again.
- Restart an explicitly active session after device reboot or app replacement when Android permits the foreground-service start.
- Steam does not acknowledge the active-games status or guarantee that playtime is credited.


## v0.30 Beta — Android Steam presence and background reliability (2026-12-28)

- Publish the Android Steam persona as Online immediately after the CM login, before sending active-game AppIDs. This matches the Windows client's Steam presence initialization.
- Start the Android foreground service automatically before submitting the first active-game status; the battery-optimization exemption remains an optional additional setting.
- Keep the CPU awake with a partial WakeLock while the foreground farming session is active, so Steam heartbeats can continue with the screen off.
- Share one native SteamBridge instance between the Android activity and foreground service.
- Handle Android 15+ dataSync foreground-service timeout by submitting an empty game list, disconnecting cleanly, releasing the WakeLock, and notifying the user. Android may limit this service to six background hours per 24-hour period.
- Monitor the native Steam connection while farming; when it drops, stop the local timer, clear stale active AppIDs, and let the next Start/Stop reconnect using the remembered refresh token.
- Add a confirmation-protected “Reset statistics” action. Resetting while active starts a fresh local statistics interval without stopping the Steam session.
- Steam does not acknowledge the active-games status or guarantee that playtime is credited.

## v0.20 Beta — Android library and session controls (2026-12-28)

- Start with an empty game library; remove the previous beta's automatically seeded CS2 (AppID 730) once during upgrade while preserving other user-added games.
- Add visible Android Start and Stop controls and connect them to the native Steam client using the pinned go-steam active-games API.
- Place Emergency Stop directly below Support the developer on Android. It submits a best-effort empty game list and disconnects the mobile Steam session; Start can reconnect from the locally stored refresh token.
- Add Go tests for AppID parsing, empty-list handling, duplicates, invalid IDs, and the 32-game limit.
- Steam does not acknowledge the active-games status or guarantee that playtime is credited.

## v1.3.8 — Background multi-game presence

- Replaced `steam://run/<AppID>` and local process inspection with a persistent SteamKit2 session that sends `ClientGamesPlayed` AppID lists.
- Games no longer need to be installed; Chronix does not open Steam's download/install prompt or launch game executables.
- Multi-select games with a click; Start all applies to selected games, or the whole library when selection is empty.
- Removed the per-game Start/Stop control. The library now has only Start all and Stop all.
- Stop all sends an empty active-games list; it no longer searches install manifests or Windows processes, fixing AppIDs such as Garry's Mod (4000).
- Closing Chronix clears the reported game list and disconnects the helper.
- Background mode requires a remembered direct Steam credential session. OpenID-only sessions cannot provide the Steam CM refresh token used by this feature.
- Added explicit warnings: this is an unofficial SteamKit2 protocol feature, Steam may ignore/change it, and recorded playtime is not guaranteed.


## v1.3.7 — Multi-game library and process stop fixes (2026-12-27)

- Fixed CS2 (AppID 730) stop detection with a narrowly scoped `cs2.exe` / `csgo.exe` process fallback when the Steam appmanifest or library path cannot be resolved.
- Expanded Steam installation discovery to common registry locations and recursively discovered Steam library folders.
- Replaced the single active-game state with a set of active AppIDs, allowing users to select another game while one or more games are running.
- Added Start all and Stop all controls; launch requests are sent sequentially to Steam with a short interval.
- Added editable custom game names while keeping the Steam AppID visible in each row.
- Preserved existing game lists and migrated the previous single-active-game preference.
- Bumped the application version to 1.3.7+10.

## v1.3.6 — Security hardening (2026-12-27)

- Audited the credential flow, Steam Guard handling, local helper IPC, DPAPI session storage, OpenID backend, and GitHub Actions workflow.
- Confirmed that the direct Steam username/password and Steam Guard code are passed only to the local helper over stdin; the Chronix backend has no credential endpoint and does not receive them.
- Added a pinned Node.js 24 setup to the GitHub Actions backend dependency audit.
- Kept remembered Steam sessions opt-in and protected with Windows DPAPI for the current Windows user.
- Added an explicit security audit and user-facing limitations. No claim is made that local malware, keyloggers, same-user processes, or administrators can be defeated by the app.
- Bumped the app to 1.3.6+9 and backend metadata to 1.1.2.

## v1.3.5 — Security review follow-up

- Changed remembered Steam sessions to opt-in by default; users must explicitly select the checkbox before a refresh token is stored.
- Disabled input-method personalization/suggestions for password and Steam Guard code fields.
- Bounded the backend per-IP rate-limit bucket map to prevent unbounded memory growth under high-cardinality traffic.
- Added stricter cross-origin and Content Security Policy headers to the OpenID backend.
- Updated Express to 4.22.3 (includes the upstream path-to-regexp security fix) and jsonwebtoken to 9.0.3; GitHub/Render now run npm audit and block high/critical advisories.
- Added a detailed security review and documented local-device threat boundaries.

## v1.3.4 — Security hardening

- Added SHA-256 pinning of the Steam authentication helper. Chronix refuses to execute the helper if its binary hash does not match the hash embedded at build time.
- Published the .NET Steam authentication helper as a self-contained single-file executable to reduce side-by-side dependency tampering.
- Reduced credential lifetime in app/helper references where practical; stopped retaining helper stderr output in memory.
- Protected DPAPI serialization buffers with `finally` cleanup, including failed writes and decrypt operations.
- Added a one-time OpenID polling key; the browser callback URL no longer contains the capability that allows polling the Chronix JWT.
- Added backend rate limits, pending-request caps, TTL session cleanup, session regeneration, secure cookies, security headers, and stronger secret validation.
- Pinned GitHub Actions to full commit SHAs, split build and release permissions, added checksums, and added public-repository artifact attestations.
- Added Dependabot update configuration for GitHub Actions, Pub, npm, and NuGet.
- Added `SECURITY_AUDIT.md` describing protections and limitations.


## v1.3.3 — Password visibility and updated support link

- Updated the in-app support destination to https://dalink.to/whygrogu.
- Added a show/hide eye button to the Steam password field in Russian and English.
- The password field returns to hidden mode when a sign-in attempt starts.
- Bumped the application version to 1.3.3+6.
- Clarified in the README that Chronix launches the actual installed game locally; it does not implement background playtime simulation.

## v1.3.2 — Donation link and Steam session build fix

- Added the initial localized **Support the developer / Поддержать разработчика** button.
- Fixed `StoredSession` creation to call its positional record constructor with all five required values, including `AccountName`.
- Added explicit null checks for SteamKit2's `SteamUser` handler to remove nullable dereference warnings in the sign-in and session-validation paths.
- Bumped the application version to 1.3.2.

## v1.3.1 — Local DPAPI session storage

- Moved remembered session storage for both sign-in methods into the Windows Steam auth helper.
- Added Steam refresh-token validation on app startup; explicitly rejected tokens are cleared, while temporary connection failures retain the local session for a later retry.
- Added local expiration checking for the browser/OpenID JWT.
- SteamKit2 refresh tokens and GuardData are protected by DPAPI and stored in `steam-auth/steam-session.bin` only when Remember session is selected.
- Browser/OpenID Chronix session tokens are protected by DPAPI in `steam-auth/openid-session.bin`.
- Signing in with one method replaces the remembered session from the other method; Sign out removes both.
- Removed `flutter_secure_storage`; remembered sessions are now stored beside the portable app so deleting its folder removes them.
- Updated privacy text and documentation to explain both authentication paths.

## v1.3.0 — Two Steam sign-in methods

- Added in-app Steam username/password sign-in using a separate .NET 10 helper based on SteamKit2 3.5.0.
- Added Steam Guard flows for mobile approval, authenticator codes, and email codes.
- Added the "Remember this session on this device" option. When enabled, the refresh token is protected with Windows DPAPI and stored beside the portable app; the password is not saved.
- Added the helper executable and its dependencies to the Windows Release package under `steam-auth/`.
- Added SteamKit2 LGPL-2.1 license notices to the repository and release package.
- Retained the separate official Steam OpenID browser sign-in method.
- Updated setup documentation and bumped the app version to 1.3.0.

## v1.2.0 — Start/Stop and language selection

- Added Russian and English interface languages with locally saved selection.
- Replaced per-row launch buttons with one selected-game Start/Stop control.
- Added Windows stop logic that resolves a Steam AppID to its installed game directory and stops processes running from that directory without closing Steam.
- Added a waiting dialog during official Steam sign-in; Steam decides whether Steam Guard confirmation is required.
- Updated setup and behavior documentation.
