# Changelog

## Windows build fix

- Added `package:flutter/services.dart` import in `lib/main.dart`.
- This import provides `FilteringTextInputFormatter` and `LengthLimitingTextInputFormatter`, which were undefined during `flutter analyze`.
- Existing deprecation notices are informational and are not the cause of the reported analyzer failure.

## Chronix icon and Windows workflow

- Added the supplied Chronix logo as the Flutter UI brand image (`assets/chronix_icon.png`).
- Added a multi-resolution Windows icon (`assets/chronix_icon.ico`) and a workflow step that installs it into the generated Windows runner.
- Updated the app bar to display the supplied Chronix logo.
- Replaced deprecated `Color.withOpacity` calls with `Color.withValues(alpha: ...)`.
- Updated `flutter analyze` to use `--no-fatal-infos`; analyzer errors and warnings remain fatal, while informational deprecation notices no longer stop the release build.
