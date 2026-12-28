# Chronix — Steam Account and Game Library Companion

Chronix includes Windows and Android clients. Both can sign in with Steam credentials using a local SteamKit2/Go Steam client and submit selected AppIDs together through Steam's ClientGamesPlayed message. An optional Steam OpenID website flow is also available when the authentication service is configured. The AppID library and display names are local to each installation and are not synchronized between devices. Steam may reject, delay, or hide the reported status; playtime credit is not confirmed by the protocol.

## What the app does

- Offers two separate Steam sign-in methods: **Sign in with username** inside Chronix, or **Sign in through Steam** using the official Steam OpenID page in the system browser.
- The in-app username flow uses a local Steam authentication component: SteamKit2 on Windows and the Go Steam bridge on Android. Each obtains Steam's RSA public key and encrypts the password before submitting the authentication request directly to Steam. The password is not sent to the Chronix OpenID backend and is not saved as a remembered credential.
- Before any local helper command is run, Chronix computes the helper EXE's SHA-256 and compares it with the expected hash embedded in the Flutter application at build time. If the helper is missing, unpinned, or changed, Chronix refuses to execute it and blocks credential entry/session access.
- Handles Steam Guard email/device codes and mobile-app confirmation when Steam requests them. If Steam does not request additional confirmation, the login completes without a Guard prompt.
- Offers **Remember this session on this device** for username/password sign-in. The option is off by default and must be explicitly selected. When selected, the Steam refresh token and GuardData are protected with Windows DPAPI and stored in `steam-auth/steam-session.bin`; the password itself is never saved.
- The browser/OpenID method stores its Chronix API session token in `steam-auth/openid-session.bin`, also protected by Windows DPAPI and checked for JWT expiry. Signing in with one method replaces the remembered session from the other method.
- Both session files live inside the portable Chronix folder, so deleting that folder removes the remembered sessions. DPAPI (`CurrentUser`) protects their contents so another ordinary Windows user account cannot decrypt them. This does not protect against malware or another attacker already running as the same Windows user, or an administrator. On startup, Chronix checks the Steam refresh token with Steam; a definite rejection clears it, while a temporary network failure keeps the protected file for another attempt. The OpenID JWT expiry is checked locally. Signing out through Chronix removes both files.
- Stores the AppID library, custom names, selected-game set, language and statistics locally on the device.
- Steam Store public app details are queried by AppID to populate a game's default display name. Custom names entered by the user take precedence.
- The library is not uploaded to the Chronix authentication service and is not synchronized across devices. Signing out of Steam does not remove the local library.
- **Start all** sends the selected AppIDs in one Steam `ClientGamesPlayed` status message. If no rows are selected, the whole library is sent.
- **Stop all** sends an empty `ClientGamesPlayed` list. There is no per-game Start/Stop button.
- Does not inspect installed game manifests, start local game executables, or open Steam installation dialogs.
- Offers Russian and English UI languages; the selection is saved locally.
- Builds the Windows x64 app and the Steam authentication helper through GitHub Actions.

Chronix does not launch `steam://run/<AppID>`, start game executables, or install games. Instead, it opens a SteamKit2 connection and sends the selected AppIDs in Steam's `ClientGamesPlayed` message. An empty list is sent by **Stop all**. This is an unofficial, undocumented-by-Valve integration path: Steam may ignore or change it, may disconnect another Steam session, and does not guarantee that any playtime will be recorded. Valve's Subscriber Agreement and game-specific rules apply; automated or falsified playtime may be restricted or prohibited. Chronix does not claim VAC immunity or guarantee account safety.

## Android companion

The Android client supports direct Steam username/password sign-in with Steam Guard, plus the optional official Steam OpenID browser flow. The native foreground service owns the Go Steam bridge, stores the remembered refresh token using Android Keystore-backed encryption, and continues monitoring the Steam session while the Flutter UI is closed.

- The active AppID list is stored by the native service and restored when the Activity is reopened.
- Selected AppIDs are submitted together in a single ClientGamesPlayed message (up to 32).
- The service checks Steam's PlayingSessionState. If another client blocks the playing session, it waits without sending another status packet and resubmits the complete list when Steam reports that the session is free.
- The notification reports Chronix's elapsed background-session duration. This is not Steam-confirmed playtime.
- Game metadata names are looked up using Steam Store App Details and cached locally. Custom names override Steam's title.
- The local game library is retained after signing out, but it does not sync to another device.

The OpenID browser method is enabled when `CHRONIX_AUTH_BASE_URL` is configured with the deployed HTTPS authentication service. Direct username sign-in works independently of that service.

### Download Android

GitHub Actions builds `Chronix-Android-universal.apk` on pushes to `main`. Versioned GitHub Releases include this APK alongside the Windows ZIP when both platform builds pass. The APK is intended for direct installation; Play Store signing and publishing are not configured.

## Steam sign-in methods

### 1. Sign in with username (inside Chronix)

The user enters their Steam account name and password in the Chronix window, then presses **Sign in**. Flutter passes the values over the local helper process's standard input; they are not added to command-line arguments and are not posted to the Chronix website/backend. The helper uses SteamKit2's credential-authentication flow. SteamKit2 obtains Steam's published RSA public key and encrypts the password before sending the credential-authentication request to Steam. The password exists in app/helper memory only for the sign-in flow and is not stored as a remembered credential.

If Steam requires a mobile confirmation, Chronix displays a waiting state while SteamKit2 polls for approval. If Steam requests a Steam Guard email or authenticator code, Chronix displays a code-entry dialog. If no Guard step is required, the sign-in completes directly. After the credential flow returns a refresh token, the helper also performs a Steam network logon with that token and checks the `LoggedOnCallback` result before showing success.

The checkbox **Remember this session on this device** is off by default. It controls whether the refresh token and returned GuardData are kept. Only when the user explicitly enables it, the helper protects them using Windows DPAPI (`CurrentUser`) and stores them in `steam-auth/steam-session.bin` beside the helper. When disabled, the helper does not persist the refresh token. On the next launch, Chronix verifies a saved SteamKit2 refresh token with Steam before restoring that credential session. If Steam rejects the token, Chronix deletes it and asks the user to sign in again; if Steam is temporarily unreachable, Chronix keeps the protected local session and can retry later. The OpenID JWT is checked for its expiry time before it is restored. To remove Chronix's local copy of the remembered session, use **Sign out** or delete the entire extracted Chronix folder. This does not necessarily revoke an already-authorized Steam device session; to revoke device access, use Steam Account Details → Manage Steam Guard / Authorized Devices and sign out unrecognized devices. Do not copy or publish `steam-session.bin` or `openid-session.bin`.

**Important:** SteamKit2 is an independent, community-developed library, not a Valve product or officially supported Steam authentication SDK. It interoperates with Steam's authentication endpoints and may need updates if Steam changes its protocol. The login flow has been implemented from SteamKit2's public API, but must be tested with real accounts and Steam Guard methods before a public release. The credential sign-in helper can keep a Steam CM session open while Chronix is running. This session is separate from the Steam desktop GUI. Steam may limit concurrent sessions or report a conflicting login; if this happens, presence requests can stop working or another session can be disconnected.

### 2. Sign in through Steam

This method is separate. The app opens the official Steam Community OpenID sign-in page in the system browser. The user enters credentials on Steam's own page; Chronix receives the verified SteamID after the server verifies the OpenID response. Steam OpenID verifies identity only; it does not give Chronix a Steam desktop-client session or the user's password. See [Steamworks: User Authentication and Ownership](https://partner.steamgames.com/doc/features/auth).

After OpenID succeeds, Chronix stores the returned SteamID and its own API session token in `steam-auth/openid-session.bin`, protected with Windows DPAPI. This is a Chronix API token, not a Steam refresh token. The OpenID method requires the hosted HTTPS service described below. The in-app username method does not use this service.

## SteamKit2 third-party component and license

The credential sign-in helper depends on **SteamKit2 3.5.0** and runs as a separate process under `steam-auth/`. SteamKit2 is distributed under **GNU LGPL v2.1**. The project includes the corresponding license text in `LICENSES/SteamKit2-LGPL-2.1.txt`, and the release package includes that file plus `THIRD_PARTY_NOTICES.md`. See the [SteamKit repository](https://github.com/SteamRE/SteamKit) for its source and current license. This project is not affiliated with or endorsed by Valve.

## Configure the optional Steam OpenID service (developer setup)

Only the **Sign in through Steam** OpenID method needs this service. The in-app SteamKit2 credential method does not send its password or refresh token to this server.

The Steam OpenID callback must be hosted at a public HTTPS address. The repository includes a Render Blueprint in `render.yaml` and the Node.js service in `backend/`.

1. Sign in to [Render](https://render.com/).
2. Select **New → Blueprint** and connect this repository.
3. Confirm the `chronix-steam-auth` service described by `render.yaml`.
4. Wait until the service is **Live**.
5. Open `https://YOUR-SERVICE.onrender.com/health`. It should return JSON containing `"status":"ok"`.
6. Copy the service's root HTTPS URL, for example `https://chronix-steam-auth.onrender.com`.
7. In GitHub, open this repository's **Settings → Secrets and variables → Actions → Variables**.
8. Create a repository variable named `CHRONIX_AUTH_BASE_URL` and set its value to the service URL from step 6 (without a trailing slash).
9. Commit a change to `main` or run **Actions → Build Chronix Windows → Run workflow** again. The URL is embedded into the newly built EXE. It is not shown to users in the app.

If `CHRONIX_AUTH_BASE_URL` is empty, the Windows build still completes; only the browser-based OpenID button is disabled. The in-app username method works independently.

Render provides `RENDER_EXTERNAL_URL`; the blueprint generates separate `JWT_SECRET` and `SESSION_SECRET` values. Do not publish these secrets or commit a real `.env` file.

For another Node.js host, set `BASE_URL`, `JWT_SECRET`, `SESSION_SECRET`, and `PORT` as described in `backend/.env.example`.

The backend stores pending OpenID login attempts in memory and uses a bounded TTL session store. Its production build runs `npm audit` and stops deployment if a high or critical dependency advisory is present. It does not receive Steam passwords, Steam Guard codes, or Steam refresh tokens. OpenID polling requires a separate random one-time key (stored server-side only as a SHA-256 hash), plus per-IP request limits. This remains a small, single-instance service; use a shared Redis/session store before scaling to multiple instances. Configure distinct random `JWT_SECRET` and `SESSION_SECRET` values of at least 32 bytes each.

## Build and download Windows

### GitHub Actions artifact

1. Push the repository to `main` or `master`. Use the v1.3.8 app and backend together because this version protects OpenID polling with a one-time key. The Steam-session remember checkbox is unchecked by default; users explicitly opt in.
2. Open **Actions → Build Chronix Windows**.
3. When the run succeeds, download the `Chronix-Windows-x64` artifact.
4. Extract it once. It contains a single `Chronix` folder with `chronix.exe`, Flutter runtime files, `steam-auth/Chronix.SteamAuth.exe`, license notices, and the `data` directory. Run `Chronix/chronix.exe`; do not move the EXE or `steam-auth` folder away from the adjacent files.

### GitHub Release

Push a version tag such as `v1.3.8`. The workflow builds the app and creates a GitHub Release with `Chronix-Windows-x64.zip` attached.

Extract the release ZIP once. Its structure is:

```text
Chronix/
  chronix.exe
  flutter_windows.dll
  other Flutter runtime DLL files
  data/
  steam-auth/
    Chronix.SteamAuth.exe  # single-file, self-contained helper
    steam-session.bin         # created locally after Remember session is selected
    openid-session.bin        # created locally after browser/OpenID sign-in
  README.md
  LICENSE
  THIRD_PARTY_NOTICES.md
  LICENSES/
    SteamKit2-LGPL-2.1.txt
```

The release ZIP contains a single Chronix folder, not another ZIP file. The `steam-session.bin` and `openid-session.bin` files are created locally at runtime; neither is included in the repository or release. Both are protected by Windows DPAPI and are removed by Chronix Sign out or by deleting the portable Chronix folder. The direct Steam password is never persisted. The release includes a SHA-256 checksum; public GitHub repositories on plans that support attestations also receive a GitHub artifact attestation that can be checked with `gh attestation verify`.

## Build locally (optional)

Install Flutter stable, .NET 10 SDK, and Visual Studio with the **Desktop development with C++** workload. Then, from the project root, run:

```powershell
flutter create --project-name chronix --org com.chronix --platforms=windows .
flutter pub get
flutter analyze --no-pub --no-fatal-infos
flutter test --no-pub
dotnet publish steam_auth_helper/Chronix.SteamAuth.csproj --configuration Release --runtime win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true --output build/steam-auth
$helperHash = (Get-FileHash build/steam-auth/Chronix.SteamAuth.exe -Algorithm SHA256).Hash.ToLowerInvariant()
flutter build windows --release --dart-define=CHRONIX_AUTH_BASE_URL=https://YOUR-SERVICE.onrender.com --dart-define=CHRONIX_STEAM_HELPER_SHA256=$helperHash
```

Copy the contents of `build/steam-auth/` to `build/windows/x64/runner/Release/steam-auth/` before distributing the app.

## Project layout

```text
.github/workflows/build.yml   Windows + Steam helper build/release workflow
assets/                       Chronix PNG, WEBP, and ICO icons
backend/                      Optional Steam OpenID authentication service
lib/main.dart                 Windows UI
lib/models/                   Saved AppID model
lib/services/                 OpenID, SteamKit2 helper IPC, background presence
steam_auth_helper/            .NET 10 SteamKit2 credential-auth helper
LICENSES/                     Third-party license texts
pubspec.yaml                  Flutter dependencies
render.yaml                   Optional Render Blueprint for OpenID
```

## License

The Chronix application code is MIT-licensed; see `LICENSE`. SteamKit2 is a separate third-party dependency under LGPL v2.1; see `LICENSES/SteamKit2-LGPL-2.1.txt` and `THIRD_PARTY_NOTICES.md`.


## Support Chronix

Chronix is free to use. If you would like to support development, use the in-app **Support the developer / Поддержать разработчика** button or visit https://dalink.to/whygrogu. Donations are optional and do not unlock paid features.


### Multi-game background presence (v1.3.8)

- Add multiple Steam AppIDs, assign optional custom display names, and keep each AppID visible.
- Click any number of rows to select multiple games. The selection is persisted between app starts.
- **Start all** sends the selected AppIDs. If no rows are selected, it sends the entire library.
- **Stop all** sends an empty `ClientGamesPlayed` list. No per-game Start/Stop button exists.
- Game installation is not required: Chronix never launches `steam://run/<AppID>` or checks local game manifests/processes.
- The UI reports that a list was sent; it cannot verify Steam accepted the status or recorded playtime.

Background presence currently requires **Sign in with username** and the **Remember this session on this device** option, because the helper needs the locally DPAPI-protected Steam refresh token. Browser OpenID confirms identity but does not provide the Steam CM token required for this feature. The Windows SteamKit2 helper remains connected for the active Chronix session. Steam may temporarily block a second client from announcing gameplay; Chronix now observes PlayingSessionState and waits before resubmitting the selected list. Steam still does not acknowledge the status or confirm playtime credit.
