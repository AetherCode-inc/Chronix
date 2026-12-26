# Обновление Chronix в GitHub

1. Распакуйте архив проекта.
2. Откройте существующий репозиторий и выберите ветку `main`.
3. Замените старые файлы новыми файлами из архива. Сам репозиторий удалять не нужно.
4. Убедитесь, что `.github/workflows/build.yml` загружен именно по этому пути.
5. Сделайте commit в `main`.
6. Один раз настройте Render backend и GitHub repository variable `CHRONIX_AUTH_BASE_URL` по инструкции в README.md. Без этой переменной приложение соберётся, но Steam-вход будет отключён.

## Где найти результат сборки

- Для проверки: **Actions → Build Chronix Windows → Artifacts → Chronix-Windows-x64**. После распаковки артефакта должна появиться папка `Chronix` с EXE, DLL и `data`.
- Для публикации: создайте и отправьте тег вида `v1.1.0`. Workflow автоматически создаст GitHub Release с ZIP. Внутри этого ZIP будет папка `Chronix`, а не ещё один ZIP.

## Безопасность входа Steam

В Chronix нет собственных полей для сбора Steam-пароля или Steam Guard-кода. Кнопка открывает официальный вход Steam в системном браузере. Никогда не добавляйте код, который отправляет Steam-пароль на сервер Chronix.


## Updating to the Start/Stop and bilingual version

Replace the existing repository contents with this archive and commit directly to `main`. Make sure `.github/workflows/build.yml`, `lib/`, `assets/`, `backend/`, and `pubspec.yaml` are included. The Windows workflow will build the release automatically.
