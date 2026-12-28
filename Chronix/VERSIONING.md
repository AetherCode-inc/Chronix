# Chronix versioning

Chronix release labels advance in steps of **0.10**:

- `0.10` through `0.90`: **Beta** releases.
- `1.00`: first stable **Release**.
- Versions after `1.00` continue in `0.10` steps and remain **Release** channel.

The Flutter package version keeps the three-part version plus a monotonically
increasing build number. For example, `0.10.0+23` is displayed in release
titles and tags as `0.10 Beta` / `v0.10`; `1.0.0+32` is displayed as
`1.00 Release` / `v1.00`.

Only the APK and Windows ZIP are published as release assets. SHA-256 files
remain available as internal GitHub Actions artifacts for build verification,
but are not attached to GitHub Releases.
