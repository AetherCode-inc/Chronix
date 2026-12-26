# Обновление Chronix до v1.3.1

1. Распакуйте архив проекта.
2. Откройте существующий репозиторий GitHub и выберите ветку `main`.
3. Замените старые файлы новыми файлами из архива. Сам репозиторий удалять не нужно.
4. Убедитесь, что папки `.github/workflows`, `steam_auth_helper`, `LICENSES`, `lib`, `assets` и файл `THIRD_PARTY_NOTICES.md` загружены полностью.
5. Сделайте commit непосредственно в `main`.
6. Откройте **Actions → Build Chronix Windows**. Workflow сначала анализирует Flutter-код и тесты, затем собирает .NET SteamKit2 helper и Windows EXE.

## Что изменено в v1.3.1

- Вход по логину и паролю внутри Chronix. При следующем запуске Steam refresh token проверяется в Steam; если Steam явно отклоняет его, Chronix удаляет сохранённую сессию.
- Steam Guard: push-подтверждение в Steam Mobile, код-аутентификатор или код из email — в зависимости от того, что запросит Steam.
- Checkbox «Запомнить сессию на этом устройстве». Steam refresh token и GuardData для входа по логину хранятся в DPAPI-защищённом файле рядом с helper только при включённом checkbox; пароль не сохраняется. Токен сессии OpenID также хранится локально в DPAPI-защищённом файле.
- Отдельная кнопка «Войти через Steam», которая открывает официальный Steam OpenID в браузере.
- Сборка helper и включение его DLL/.NET-зависимостей в артефакт в папке `steam-auth`.

## Результат сборки

- **Actions → Artifacts → Chronix-Windows-x64** — после однократной распаковки архива будет папка `Chronix` с EXE, DLL, `data`, `steam-auth` и лицензиями.
- Для GitHub Release: отправьте тег `v1.3.1`. Workflow приложит ZIP с папкой `Chronix`, без вложенного ZIP.

## Настройка необязательного OpenID-входа через сайт

Только кнопке «Войти через Steam» нужен Render backend и GitHub Actions variable `CHRONIX_AUTH_BASE_URL`, настроенный по README. Вход по логину внутри программы работает независимо от этого backend.

## Безопасность

Логин и пароль для прямого входа вводятся в приложении и передаются локальному helper через stdin. SteamKit2 получает RSA-ключ Steam и шифрует пароль до отправки auth-запроса Steam. Пароль и Steam refresh token не отправляются на сервер Chronix. Steam refresh token и GuardData для входа по логину сохраняются только при выбранном checkbox; они защищены Windows DPAPI. Токен Chronix API для браузерного OpenID-входа также хранится локально в DPAPI-защищённом файле. Не публикуйте `steam-session.bin` и `openid-session.bin` и не загружайте их в GitHub.

SteamKit2 — сторонняя библиотека сообщества, не официальный продукт Valve. Перед распространением публичного релиза нужно проверить авторизацию на тестовом аккаунте с доступными методами Steam Guard. Сам helper создаёт и проверяет отдельную Steam network session через SteamKit2, но не авторизует графический Steam-клиент; установленный Steam-клиент должен быть уже вошедшим в тот же аккаунт для запуска игр и учёта часов.


## v1.3.2 changes

- The in-app **Поддержать разработчика / Support the developer** button opens https://dalink.to/lovewife.
- The Steam helper now constructs `StoredSession` with all five positional record arguments, including `AccountName`.
- SteamUser handler nullability is checked before use.
- Application version is `1.3.2+5`.
