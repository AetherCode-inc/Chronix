# Changelog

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
