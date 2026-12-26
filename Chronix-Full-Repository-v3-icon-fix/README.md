# Chronix — Windows edition

Chronix is a small Windows desktop app for signing in to Steam and launching games by Steam AppID through the installed Steam client.

This repository is intentionally **Windows-only for the first release**. Android and iOS builds are postponed until the Windows version is stable.

## What the first version does

- Sign in with Steam using the official Steam OpenID page. Chronix never asks for or stores your Steam password.
- Add and remove games using their numeric Steam AppID.
- Save the list of AppIDs locally on this Windows PC.
- Send a launch command to the Steam client using `steam://run/<APPID>`.
- Build the Windows x64 release ZIP automatically with GitHub Actions.
- Use the supplied Chronix logo in the app UI and as the native Windows executable icon.

## Important limitations

- The app sends a launch request to Steam; it does not simulate playtime or bypass Steam.
- Steam must be installed and running, and the game must actually launch for Steam to record a session.
- The current release does not read the user's full Steam library automatically, show verified playtime, or terminate running games.
- Steam sign-in requires the small HTTPS backend described below. The password is entered only on Steam's official website.

## 1. Upload the project to GitHub

1. Download and extract the Chronix Windows source ZIP.
2. Open the extracted `Chronix-Windows` folder.
3. Upload **the contents of that folder** to the root of your GitHub repository. Do not upload only the outer folder as a nested directory unless you keep the workflow file inside it.
4. Check that the repository contains these paths:

   ```text
   .github/workflows/build.yml
   lib/main.dart
   lib/models/game_entry.dart
   lib/services/auth_service.dart
   lib/services/game_launcher.dart
   backend/server.js
   pubspec.yaml
   README.md
   ```

5. Commit the files to `main` or `master`.
6. Open the **Actions** tab. The `Build Chronix Windows` workflow should start automatically. You can also start it manually using **Run workflow**.

The workflow searches for the Flutter project folder, so it also works if you accidentally place the project one folder below the repository root. It builds only Windows; it will not start an Android job.

## 2. Download the Windows application

After the workflow completes successfully:

1. Open the successful `Build Chronix Windows` run in GitHub Actions.
2. Find **Artifacts** at the bottom of the run page.
3. Download `Chronix-Windows-x64`.
4. Extract the ZIP completely into one folder.
5. Run `chronix.exe` from that folder. Do not move the EXE away from the adjacent DLL files or the `data` folder.

The artifact is a ZIP containing the EXE and Flutter runtime files, not a single-file installer.

## 3. Deploy the Steam sign-in backend

Steam OpenID sign-in needs a public HTTPS callback endpoint. The app cannot complete Steam sign-in until this backend is deployed.

The repository includes a Render Blueprint in `render.yaml` and the Node.js service in `backend/`.

1. Create or sign in to an account at [Render](https://render.com/).
2. Choose **New** → **Blueprint** and connect this GitHub repository.
3. Confirm the `chronix-steam-auth` web service described by `render.yaml`.
4. Wait until the service is **Live**.
5. Open `https://YOUR-SERVICE.onrender.com/health`. It should return JSON with `"status":"ok"`.
6. Copy the service's root HTTPS URL, for example `https://chronix-steam-auth.onrender.com`.
7. Paste this URL into the **Адрес сервера авторизации** field in Chronix and click **Войти через Steam**.
8. Complete sign-in on the official Steam page, then return to Chronix.

Render provides `RENDER_EXTERNAL_URL`; the blueprint generates separate `JWT_SECRET` and `SESSION_SECRET` values. Do not publish these secrets or commit a real `.env` file.

For another Node.js host, set these environment variables:

- `BASE_URL`: the public HTTPS URL of the backend;
- `JWT_SECRET`: a long random secret;
- `SESSION_SECRET`: a separate long random secret;
- `PORT`: the port supplied by the host.

The backend uses an in-memory store for pending login attempts. This is sufficient for a small single-instance MVP, but a production multi-instance deployment should use a shared session/request store.

## 4. Build locally (optional)

Install Flutter stable and Visual Studio with the **Desktop development with C++** workload. Then, from the project root, run:

```powershell
flutter create --project-name chronix --org com.chronix --platforms=windows .
flutter pub get
flutter analyze
flutter test
flutter build windows --release
```

The Windows release files are normally created in `build/windows/x64/runner/Release/`.

## Project layout

```text
.github/workflows/build.yml   Windows GitHub Actions workflow
backend/                               Steam OpenID backend
lib/main.dart                          Windows app UI
lib/models/game_entry.dart              Saved AppID model
lib/services/auth_service.dart          Steam sign-in client
lib/services/game_launcher.dart         Steam URI launcher
pubspec.yaml                            Flutter dependencies
render.yaml                             Render Blueprint
```

## License

MIT. See `LICENSE`.


## Исправление сборки (Windows)

В текущей версии `CardTheme` заменён на `CardThemeData`, как требует актуальный Flutter SDK. Тест `test/widget_test.dart` приведён к реальному классу приложения `ChronixApp`. Workflow дополнительно удаляет устаревший автоматически созданный тест, если в старой копии репозитория он ссылается на `material_ui` или `MyApp`. Информационные сообщения Flutter о deprecated API не являются ошибками сборки.

## App branding

The supplied Chronix artwork is stored in `assets/chronix_icon.png` for the Flutter interface and `assets/chronix_icon.ico` for the native Windows runner. During CI, the workflow creates the Windows runner files (when missing) and copies the ICO into `windows/runner/resources/app_icon.ico` before building.

The CI analyzer command uses `flutter analyze --no-pub --no-fatal-infos`. Info-level deprecation notices are reported but do not stop the build; actual analyzer errors and warnings still fail the workflow.
