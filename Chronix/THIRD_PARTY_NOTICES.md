# Third-party notices

## SteamKit2 3.5.0

The Windows credential sign-in helper uses SteamKit2, a community-developed library maintained at:

- Source: https://github.com/SteamRE/SteamKit
- Package: https://www.nuget.org/packages/SteamKit2/3.5.0
- License: GNU Lesser General Public License, version 2.1 (LGPL-2.1)

The relevant license text is included in `LICENSES/SteamKit2-LGPL-2.1.txt`. The release package distributes SteamKit2 as a separate managed DLL dependency in the `steam-auth` directory. The helper is an independent executable/process, separate from the Flutter Chronix application. Recipients may replace or modify the LGPL-covered SteamKit2 library in accordance with the LGPL and may use a compatible modified library with the helper. The complete corresponding source is available from the upstream SteamKit repository at the URL above; the exact upstream version used is 3.5.0.

SteamKit2 is not an official Valve product, is not endorsed by Valve, and may require updates if Steam changes its authentication protocol.

## go-steam (Android native authentication)

The Android credential sign-in bridge uses the community-developed `go-steam` library:

- Source: https://github.com/paralin/go-steam
- Revision: `9a7f19d8abe870053addc3f565238efe67737053`
- License: BSD 3-Clause

The complete BSD 3-Clause license text is included in the Android APK at `assets/licenses/go-steam-LICENSE.txt` and is also retained in `steam_mobile/LICENSE.txt`. The library performs the Steam authentication exchange locally in the Android app; the Chronix backend does not receive the Steam password.

go-steam is not an official Valve product, is not endorsed by Valve, and may require updates if Steam changes its authentication protocol.
