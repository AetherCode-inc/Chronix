# Chronix — Windows

Chronix is a free, open-source Windows launcher that sends the installed Steam client a launch command for a game by its Steam AppID.

## What the app does

- Signs in with Steam OpenID.
- Stores the SteamID and Chronix session token in Windows secure storage.
- Does **not** ask for or store the user's Steam password.
- Saves a local list of AppIDs.
- Lets the user select one game and control it with one **Start / Stop** button.
- Opens games through the installed Steam client using the `steam://run/<APPID>` protocol.
- Stops a game by locating its Steam `appmanifest_<APPID>.acf` and terminating processes whose executable paths are inside that game's install directory. It does not close Steam itself.
- Offers Russian and English UI languages; the selection is saved locally.
- Builds a Windows x64 release through GitHub Actions.

Chronix does not verify that a game remains running or guarantee that Steam records playtime. Steam and each game control their own playtime and anti-cheat systems. Chronix does not modify game files or memory. It does not provide a guarantee about decisions by Steam/VAC or a game publisher. Users should follow Steam's and each game's rules.

## Steam sign-in and Steam Guard

Chronix uses Steam OpenID. When the user presses **«Войти» / "Sign in"**, the app opens the Steam sign-in flow in the system browser. The user enters their Steam login and password on the official Steam page. If Steam Guard is enabled, Steam itself asks for the additional confirmation; if it is not enabled, no Guard step is required. While the OpenID flow is pending, Chronix displays a waiting dialog. The backend verifies the OpenID response and returns the SteamID to the app.

The app intentionally does not collect a password or Steam Guard code in its own form and never receives either value. This follows Steam's browser-based OpenID flow: Steam sends the user to its own sign-in form and redirects back to the relying site after authentication. The app stores its own Chronix session token and SteamID in Windows secure storage; this is not a Steam client login token and does not sign the desktop Steam client in or detect every external Steam-session revocation. To launch games, the Steam desktop client must be installed and signed into the intended account. See [Steamworks: User Authentication and Ownership](https://partner.steamgames.com/doc/features/auth).

The authentication server address is a build-time setting. End users do not need to know it or type it into Chronix.

## Configure the Steam authentication service (developer setup)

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

If `CHRONIX_AUTH_BASE_URL` is empty, the Windows build can still complete, but Steam sign-in is disabled in that build and the app explains that the service has not been configured.

Render provides `RENDER_EXTERNAL_URL`; the blueprint generates separate `JWT_SECRET` and `SESSION_SECRET` values. Do not publish these secrets or commit a real `.env` file.

For another Node.js host, set:

- `BASE_URL`: the public HTTPS URL of the backend;
- `JWT_SECRET`: a long random secret;
- `SESSION_SECRET`: a separate long random secret;
- `PORT`: the port supplied by the host.

The backend stores pending login attempts in memory. This is suitable only for a small, single-instance MVP. A production multi-instance deployment should use a shared session/request store.

## Build and download Windows

### GitHub Actions artifact

1. Push the repository to `main` or `master`.
2. Open **Actions → Build Chronix Windows**.
3. When the run succeeds, download the `Chronix-Windows-x64` artifact.
4. Extract the downloaded ZIP once. It contains a single `Chronix` folder with `chronix.exe`, Flutter DLLs, and the `data` directory. Run `Chronix/chronix.exe`; do not move the EXE away from the adjacent runtime files.

### GitHub Release

To publish a release automatically, push a version tag such as `v1.1.0`. The workflow builds the app and creates a GitHub Release with `Chronix-Windows-x64.zip` attached.

Extract the release asset ZIP once. Its structure is:

```text
Chronix/
  chronix.exe
  flutter_windows.dll
  other runtime DLL files
  data/
```

There is no ZIP file nested inside the release ZIP. The ZIP is simply the distribution container for the `Chronix` folder.

## Build locally (optional)

Install Flutter stable and Visual Studio with the **Desktop development with C++** workload. Then, from the project root, run:

```powershell
flutter create --project-name chronix --org com.chronix --platforms=windows .
flutter pub get
flutter analyze --no-pub --no-fatal-infos
flutter test --no-pub
flutter build windows --release --dart-define=CHRONIX_AUTH_BASE_URL=https://YOUR-SERVICE.onrender.com
```

The Windows release files are normally created in `build/windows/x64/runner/Release/`.

## Project layout

```text
.github/workflows/build.yml   Windows build and release workflow
assets/                       Chronix PNG, WEBP, and ICO icons
backend/                      Steam OpenID authentication service
lib/main.dart                 Windows UI
lib/models/                   Saved AppID model
lib/services/                 Steam authentication and game start/stop controller
pubspec.yaml                  Flutter dependencies
render.yaml                   Render Blueprint
```

## Support and contributions

Chronix is free software. Its source code is available in this repository under the MIT license. A donation/support destination has not yet been configured in the app; add a real support URL before presenting an in-app support button.

## License

MIT. See `LICENSE`.
