# Обновление Chronix до v1.3.6

1. Распакуйте архив проекта.
2. Откройте существующий репозиторий GitHub и выберите ветку `main`.
3. Замените файлы в репозитории содержимым папки `Chronix` из архива. Сам репозиторий удалять не нужно.
4. Убедитесь, что `.github/workflows/build.yml`, `.github/dependabot.yml`, `lib`, `assets`, `steam_auth_helper`, `LICENSES`, `backend` и `pubspec.yaml` присутствуют в корне репозитория.
5. Сделайте commit непосредственно в `main`.
6. Если Render подключён к репозиторию, дождитесь успешного redeploy backend. Используйте backend и Windows-клиент из одной версии: старые клиенты v1.3.3 не передают новый одноразовый ключ OpenID polling.
7. Откройте **Actions → Build Chronix Windows** и проверьте результат сборки.

## Что включено в v1.3.6

- Source-level security review: `SECURITY_AUDIT.md`.
- Credential login: пароль и Steam Guard-код передаются локальному `Chronix.SteamAuth.exe` через stdin, не в аргументах процесса и не на backend Chronix.
- SteamKit2 получает парольный RSA-ключ Steam и шифрует пароль до отправки Steam; SteamKit2 является сторонней библиотекой, не официальным продуктом Valve.
- SHA-256 pinning: Chronix отказывается запускать локальный helper, если его SHA-256 не совпадает с хешем, встроенным в этот же exe при сборке.
- Remembered Steam session is opt-in and unchecked by default; refresh token/GuardData are protected with Windows DPAPI `CurrentUser`. Password is never persisted.
- OpenID backend has one-time poll-key protection, rate limits, bounded in-memory state, secure cookies, security headers, and no password/Steam Guard credential endpoint.
- GitHub Actions uses least-privilege job permissions, full-SHA action pins, a pinned Node.js 24 setup, backend dependency audit, a release SHA-256 checksum, and artifact attestation where supported.
- Donation link: https://dalink.to/whygrogu.
- App version: `1.3.6+9`; backend metadata version: `1.1.2`.

## Получение EXE

- После успешного запуска workflow скачайте **Actions → Artifacts → Chronix-Windows-x64**.
- Для публикации GitHub Release создайте тег `v1.3.6`. Workflow приложит ZIP с одной папкой `Chronix`, внутри которой находятся EXE, DLL, `data` и `steam-auth`.
- Release ZIP includes a SHA-256 checksum. Download both files from the same official release and verify the checksum before running the EXE.

## Важные ограничения безопасности

- Chronix does not send the direct-login password or Steam Guard code to the Chronix backend. It cannot protect against malware, keyloggers, debuggers, malicious processes running as the same Windows user, or an administrator on the user's PC.
- DPAPI `CurrentUser` protects saved session files from other ordinary Windows user accounts; it does not protect from malware running as the logged-in user or an administrator.
- If a session is suspected compromised, sign out in Chronix and revoke the device in Steam Account Details → Manage Steam Guard / Authorized Devices.
- No Authenticode signing certificate is configured. SHA-256 and GitHub attestations improve integrity/provenance checks but do not prove the program is malware-free.
- Do not commit `.env`, production secrets, `steam-session.bin`, `openid-session.bin`, Steam Guard codes, or real credential data.


## v1.3.7 update

This update adds multi-game controls, editable game labels, and improved CS2 AppID 730 process detection. Replace the repository contents, including `.github`, `lib`, `test`, and `steam_auth_helper`, and commit directly to `main`.
