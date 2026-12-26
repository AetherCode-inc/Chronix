# Chronix security review — v1.3.6

**Review scope:** source code in this repository: Flutter UI and auth service, the local .NET/SteamKit2 helper, Node.js Steam OpenID backend, packaging workflow, and repository ignore rules.

**Important:** this is a source review and hardening pass, not an external penetration test, malware scan, code-signing audit, or proof that a built EXE is safe. Flutter and .NET SDKs were not available in the review environment, so the final Windows binary must still be compiled and tested by GitHub Actions and then checked on a clean Windows machine.

## Findings and changes

### Steam username/password login

- The password is collected by the Chronix UI and passed to the local `Chronix.SteamAuth.exe` helper through the child process standard-input pipe. It is not placed in process command-line arguments and is not posted to the Chronix Node.js backend.
- The helper uses SteamKit2's credential-authentication flow. SteamKit2 obtains Steam's RSA public key and encrypts the password before submitting the authentication request to Steam. Network traffic to Steam must still be protected by HTTPS/TLS as provided by SteamKit2/the operating system.
- The app and helper do not intentionally write the password or Steam Guard codes to logs or files. The app now drops its UI/controller references immediately after handing off the sign-in request; the helper drops its deserialized request references and clears its local string references as soon as practical.
- .NET strings and Dart strings are immutable managed strings. Assigning an empty string drops references but does **not** guarantee the old bytes are immediately erased from process memory. A local debugger, memory dump, keylogger, malware running as the same user, or an administrator may still capture credentials while they are being entered or processed.
- The helper's stderr stream is drained rather than retained in an app-side diagnostic buffer. User-visible errors are generic and do not include raw exception details or request bodies.

### Local helper integrity

- The .NET helper is published as a self-contained single-file EXE.
- The Windows build computes the helper EXE's SHA-256 and embeds that exact digest in the Flutter executable with `--dart-define`.
- Before invoking any helper command (credential login, session restore, OpenID session save, or logout), Chronix hashes the helper and compares it with the embedded expected digest. Missing, unpinned, or changed helper binaries fail closed: the helper is not run and credential login is blocked.
- This check protects against replacing only the helper while leaving the Chronix executable intact. It does **not** protect against an attacker who can replace both `chronix.exe` and the helper, compromise the build workflow/repository, or run malicious code under the same Windows account. Code signing and strict repository/release controls are still recommended for public distribution.

### Remembered sessions

- Remembered sessions are opt-in and unchecked by default. The password itself is not saved. Only when the user explicitly selects **Remember this session**, the Steam refresh token and GuardData are serialized and protected with Windows DPAPI using `DataProtectionScope.CurrentUser`.
- The separate OpenID method stores a Chronix API JWT, not a Steam password or Steam refresh token, using the same DPAPI protection.
- Plaintext serialization buffers are zeroed in `finally` blocks after DPAPI protection/unprotection attempts. This reduces buffer lifetime but does not erase immutable strings created by JSON deserialization or SteamKit2.
- DPAPI `CurrentUser` prevents another ordinary Windows user account from decrypting these files. It does not protect against malware/processes running as the same Windows user, an administrator, or a compromised Windows account. DPAPI is encryption at rest, not an endpoint anti-malware boundary.
- Session files live next to the portable app and are excluded by `.gitignore`. They are not meant to be committed or included in release ZIPs. Signing out deletes Chronix’s local copies; deletion is best-effort at the filesystem level and cannot guarantee physical overwriting on SSDs or journaled filesystems. It does not necessarily revoke an already-authorized Steam device session. To revoke device access, the account owner should use Steam Account Details → Manage Steam Guard / Authorized Devices and sign out devices they do not recognize.

### Steam OpenID backend

- The backend uses Steam OpenID to verify a SteamID. It does not receive Steam passwords, Steam Guard codes, or Steam refresh tokens.
- The app receives a separate random one-time poll key over HTTPS. The backend stores only its SHA-256 hash, and the Steam browser redirect URL contains only the request ID. A request ID alone is no longer sufficient to retrieve the Chronix JWT.
- Added per-IP rate limits, a cap on pending authentication requests, a hard cap on rate-limit buckets, bounded/expiring in-memory sessions, session regeneration, secure cookies, no-store responses, stricter CSP/cross-origin headers, and stronger secret validation.
- `JWT_SECRET` and `SESSION_SECRET` must be distinct random values of at least 32 bytes. Render's generated values satisfy this requirement; never commit them or place them in the Flutter app.
- The backend still uses an in-memory session/request store and is a single-instance MVP. It is not designed for horizontal scaling; use a shared Redis/session store before running multiple service instances.

### Build and supply chain

- GitHub Actions dependencies are pinned to full commit SHAs rather than mutable version tags. Dependabot is configured to propose updates for GitHub Actions, Pub, npm, and NuGet dependencies.
- Build and release permissions are separated: the Windows build job reads repository contents and may create an artifact attestation; only the release job receives `contents: write` to publish an existing build artifact.
- The release ZIP receives a SHA-256 checksum. Public repositories on supported GitHub plans also receive a GitHub artifact attestation; private repositories where GitHub does not support attestations skip this step.
- A checksum detects accidental corruption only if the expected checksum is obtained independently. An attestation helps establish which repository/workflow/commit produced an artifact, but it does not prove that the source code is free of vulnerabilities or malicious behavior.
- The EXE is not Authenticode code-signed. For broad public distribution, obtain a code-signing certificate and sign the EXE before release so Windows users can verify publisher identity.

### Additional v1.3.6 hardening

- Remembered Steam sessions are now **opt-in**: the checkbox is unchecked by default. A refresh token is persisted only after the user deliberately enables the option.
- Password and Steam Guard code fields disable autocorrect, suggestions, and IME personalized learning where the Windows text-input stack honors those flags. This reduces accidental input-method retention; it is not protection against keyloggers or endpoint malware.
- The backend rate-limit map now has a fixed upper bound. When saturated by high-cardinality traffic it returns HTTP 503 rather than growing without limit.
- Added Content Security Policy, Cross-Origin-Opener-Policy, Cross-Origin-Resource-Policy, and X-Permitted-Cross-Domain-Policies headers.
- Updated Express to 4.22.3, which includes the upstream path-to-regexp fix for CVE-2026-4867, and jsonwebtoken to 9.0.3. The GitHub build and Render deployment run `npm audit` and fail for high/critical advisories. GitHub Actions sets up Node.js 24 from a full-SHA-pinned action before dependency resolution and audit. Express 4 remains in maintenance and is scheduled to reach end-of-life on December 31, 2027; plan a tested Express 5 migration before then. [Express release](https://github.com/expressjs/express/releases) [Express support policy](https://expressjs.com/en/support/).

### Dependency verification snapshot

- The backend direct dependency versions are pinned exactly. The CI and Render build now resolve a temporary npm lockfile and run `npm audit --omit=dev --audit-level=high`, so deployment/build is blocked if npm reports a high or critical advisory in the resolved production dependency tree. This repository does not yet commit a generated `package-lock.json`; dependency resolution can therefore vary between deployments, although each deployment is audited.
- As checked on 2026-12-27, Express 4.22.3 is the patched 4.x release containing the upstream `path-to-regexp` CVE-2026-4867 fix; Express 4 remains in maintenance and has a published end-of-life date of 2027-12-31. [Express release notes](https://github.com/expressjs/express/releases) [Express support policy](https://expressjs.com/en/support/).
- SteamKit2 3.5.0 is a community-developed library, not a Valve product. A third-party package scan currently reports no known vulnerabilities for this package version, but that is not a guarantee or independent code audit. [NuGet package](https://www.nuget.org/packages/SteamKit2/) [package scan](https://secure.software/nuget/packages/steamkit2).

## Additional limitations from this review

- No generated `package-lock.json` is committed because dependency resolution could not be completed in the review environment. CI and Render generate a temporary lock during deployment and audit the resolved dependency tree. This catches known npm advisories at build time but does not give the repository fully reproducible transitive dependency resolution. Commit a reviewed lockfile once it can be generated and validated.
- The current source review is static. It does not include dynamic testing of the Steam authentication protocol, a penetration test, code-signing verification, Windows memory inspection, or a full audit of SteamKit2 internals.
- No software can promise that credentials are safe on a compromised computer. Use a clean, updated Windows installation and download builds only from the official repository's Releases.

## Direct answers

**Can another user get a Steam password from the Chronix backend?** The reviewed code contains no path that sends the direct-login password or Steam Guard code to the Chronix backend. The backend only participates in the separate OpenID flow.

**Can another ordinary Windows account read a remembered password?** The password is not remembered. Session tokens are protected using DPAPI for the current Windows user, so another ordinary user account cannot normally decrypt those token files. Remembering the session is now off by default and requires an explicit opt-in.

**Can malware on the same PC get the password or active session?** Yes, potentially. Malware, a keylogger, a debugger, a process with sufficient privileges, or an attacker controlling the same Windows account may capture keystrokes, inspect process memory, or use the user's DPAPI context. Chronix cannot guarantee protection from a compromised endpoint.

**Does the SHA-256 helper check prove the whole app is genuine?** No. It protects the helper relative to the Flutter executable that contains the expected hash. It cannot prove the Flutter executable itself is genuine. Use the official GitHub Release, verify its checksum/attestation, and add Authenticode signing before wide distribution.

## Release checklist

1. Run GitHub Actions from the reviewed `main` commit and confirm both Flutter analysis/tests and .NET helper publish succeed.
2. Test with a separate Steam test account first, including password rejection, email Guard code, mobile confirmation, remembered session, sign-out, and restart.
3. Download the Release ZIP directly from the official repository. Verify the SHA-256 checksum and, where available, the GitHub attestation.
4. Confirm no `steam-session.bin`, `openid-session.bin`, `.env`, or real secret values are present in the repository or release archive.
5. Protect `main` and version tags, require two-factor authentication on GitHub, and limit repository write access to trusted maintainers.
6. Before a public release, arrange an independent security review and sign the Windows binaries.
