# Changelog

## Windows build fix

- Added `package:flutter/services.dart` import in `lib/main.dart`.
- This import provides `FilteringTextInputFormatter` and `LengthLimitingTextInputFormatter`, which were undefined during `flutter analyze`.
- Existing deprecation notices are informational and are not the cause of the reported analyzer failure.
