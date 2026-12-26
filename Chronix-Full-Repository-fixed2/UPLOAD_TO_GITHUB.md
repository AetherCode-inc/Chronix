# Загрузка полного Chronix в GitHub

Этот архив — полный исходный репозиторий Chronix Windows MVP.

## Вариант через сайт GitHub

1. Распакуйте архив в отдельную папку.
2. Откройте нужный репозиторий и выберите ветку `main`.
3. Удалите старые файлы проекта из репозитория (сам репозиторий удалять не нужно).
4. Загрузите **содержимое** распакованной папки, а не только внешний ZIP-файл.
5. Убедитесь, что `.github/workflows/build.yml` присутствует в репозитории по этому точному пути.
6. Сделайте commit в `main`.
7. Перейдите в Actions и откройте `Build Chronix Windows`.

Если браузерная загрузка не показывает папку `.github`, создайте файл вручную через `Add file` → `Create new file` с путём `.github/workflows/build.yml` и вставьте содержимое workflow из архива.

## Структура в корне репозитория

```text
.github/workflows/build.yml
backend/server.js
backend/package.json
lib/main.dart
lib/models/game_entry.dart
lib/services/auth_service.dart
lib/services/game_launcher.dart
test/game_entry_test.dart
test/widget_test.dart
pubspec.yaml
README.md
render.yaml
LICENSE
```

Windows runner (`windows/`) генерируется workflow командой `flutter create`, если его ещё нет. Это сделано специально, чтобы GitHub Actions мог собрать Windows-проект из исходников без заранее созданных платформенных файлов.
