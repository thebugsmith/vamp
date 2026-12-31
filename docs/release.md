# Releasing Vamp

Releases are built from version tags. A tag such as `v1.2.0` sets:

- Android `versionName` to `1.2.0`
- Android `versionCode` to the Git commit count at the tag
- Linux `version.json` to the same version and build number
- Release asset names with the tag, for example `vamp-android-v1.2.0.apk` and `vamp-linux-x64-v1.2.0.tar.gz`
- A short release changelog generated from commits since the previous tag

## One-time signing setup

Create a release keystore and keep it somewhere safe outside the repo. Losing this file means you cannot update an app already installed with it.

```bash
mkdir -p ~/.config/vamp/release
keytool -genkeypair -v \
  -keystore ~/.config/vamp/release/vamp-release.jks \
  -keyalg RSA -keysize 4096 -validity 10000 \
  -alias vamp \
  -dname "CN=Vamp, O=thebugsmith, C=IN" \
  -storepass 'change-me' -keypass 'change-me'
chmod 600 ~/.config/vamp/release/vamp-release.jks
```

For local release builds, copy `mobile/android/key.properties.example` to `mobile/android/key.properties` and fill in the keystore path, alias and passwords. `key.properties` is gitignored.

For GitHub Actions, add these repository secrets:

```bash
base64 -w0 ~/.config/vamp/release/vamp-release.jks > /tmp/vamp-release.jks.b64
gh secret set ANDROID_KEYSTORE_BASE64 -R thebugsmith/vamp < /tmp/vamp-release.jks.b64
shred -u /tmp/vamp-release.jks.b64

gh secret set ANDROID_KEYSTORE_PASSWORD -R thebugsmith/vamp --body 'your-store-password'
gh secret set ANDROID_KEY_ALIAS -R thebugsmith/vamp --body 'vamp'
gh secret set ANDROID_KEY_PASSWORD -R thebugsmith/vamp --body 'your-key-password'
```

The build workflow refuses to publish a `v*` tag release when these secrets are missing. It also verifies that the tagged APK is not debug-signed and that the APK `versionName` and Linux `version.json` match the tag.

## Publishing a release

Update `mobile/pubspec.yaml` only when you want the next development version before tagging; tagged builds always take the tag as the source of truth and rewrite the version for the build run.

```bash
git tag -a v1.2.0 -m "Vamp 1.2.0"
git push origin v1.2.0
```

The `Build` workflow then:

1. Stamps `mobile/pubspec.yaml` with `v1.2.0` and the commit-count build number.
2. Builds a signed Android APK and a Linux desktop bundle.
3. Verifies signing and version metadata.
4. Creates the GitHub release with both assets and the generated short changelog.

Local release builds use the same versioning script:

```bash
python3 scripts/prepare_release.py --tag v1.2.0
cd mobile
flutter build apk --release
flutter build linux --release
```
