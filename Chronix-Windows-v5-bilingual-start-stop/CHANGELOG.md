# Changelog

## v1.2.0 — Start/Stop and language selection

- Added Russian and English interface languages with locally saved selection.
- Replaced per-row launch buttons with one selected-game Start/Stop control.
- Added Windows stop logic that resolves a Steam AppID to its installed game directory and stops processes running from that directory without closing Steam.
- Added a waiting dialog during official Steam sign-in; Steam decides whether Steam Guard confirmation is required.
- Kept Steam credentials on the official Steam sign-in page; Chronix only receives an OpenID identity result.
- Updated setup and behavior documentation.

## Previous versions


## Next Windows update

- Replaced the hero banner with a privacy, source-code, and usage explanation.
- Removed the editable authentication-server URL from the end-user interface.
- Moved the authentication endpoint to the `CHRONIX_AUTH_BASE_URL` build variable.
- Reworked Steam sign-in messaging: login, password, and Steam Guard are entered on Steam's official page, not inside Chronix.
- Changed the primary sign-in button to “Подтвердить вход через Steam Guard”.
- Changed Windows packaging so both the Actions artifact and the GitHub Release ZIP extract to a `Chronix/` folder containing the EXE, DLLs, and `data/` directory, with no nested ZIP.
- Added automatic GitHub Release publishing for version tags matching `v*`.
- Clarified that Chronix cannot guarantee immunity from Steam/VAC or other game-specific account restrictions.
