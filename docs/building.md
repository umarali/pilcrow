# Building Pilcrow

Use macOS 26 or later and Xcode 26 or later, with full Xcode selected by
`xcode-select`. Run these commands from the repository root.

```sh
xcrun swift build
./tools/test.sh
./tools/build-app.sh          # release configuration
./tools/build-app.sh --debug  # debug configuration
```

The script replaces `build/Pilcrow.app` and signs both executables. Launch
with `open build/Pilcrow.app` so macOS attributes permissions to Pilcrow.
Running the executable directly from Terminal can attribute permissions to
Terminal. Build and test commands leave the app closed.

## Local signing

Use a stable identity so macOS can associate permissions with Pilcrow across
rebuilds. List available identities and pass the SHA-1 for an existing Apple
Development identity.

```sh
security find-identity -v -p codesigning
PILCROW_SIGN_IDENTITY='SHA-1 from the list' ./tools/build-app.sh
```

If you leave `PILCROW_SIGN_IDENTITY` unset, the script selects a unique
`Pilcrow Local Signing` identity if present. Otherwise it uses ad-hoc signing,
which can require regranting permissions after a rebuild.

If you have no Apple Development identity, `./tools/create-local-signing-identity.sh`
creates a local certificate and imports its private key into your login
keychain. In Keychain Access, open the certificate's **Get Info → Trust** and
set **Code Signing** to **Always Trust**. Run `security find-identity -v -p codesigning`
again to check that the identity is available.

## Reset permissions for a manual test

Quit Pilcrow first. Its bundle ID is `org.pilcrow.app`. These commands reset
consent and clear saved settings for your account.

```sh
tccutil reset All org.pilcrow.app
defaults delete org.pilcrow.app
```

To reset consent for just one service, use `ScreenCapture` or `Microphone`
in place of `All`. You can keep your settings: after a Screen Recording reset,
**Open Settings ↗** asks macOS again, which brings back its prompt and lists
Pilcrow in System Settings. Reopen the bundle
and follow [Manual testing](manual-testing.md).

## Release

Pushing a tag such as `v0.1.0` runs the
[release workflow](../.github/workflows/release.yml) on GitHub. It checks the
secrets, that the tag is `v` followed by `PilcrowCore.version` and that the
tagged commit is on `main`, then runs the tests and builds with
`tools/build-app.sh` using the Developer ID identity. The build is for Apple
silicon (arm64) only, and the workflow fails if a binary is anything else.
It notarizes and staples the app and checks the app unpacked from the final zip
with `spctl` and `codesign`. Just before it creates the release, it checks
that the tag on GitHub still points at the commit it built, and stops if not.
It then uploads `Pilcrow-0.1.0.zip` and its SHA-256 to a draft GitHub Release.
The notes start with the built commit, followed by generated notes. Nothing is
public until you publish the draft. The workflow has not run yet. Its first successful run and
published release complete [#1](https://github.com/umarali/pilcrow/issues/1).

### Secrets

In the repository's **Settings → Environments**, create an environment named
`release`, limit it to tags matching `v*`, and add these secrets to it.
Repository secrets also work, but then every workflow can read them.

- `DEVELOPER_ID_P12`: your Developer ID Application certificate and its
  private key, exported from Keychain Access as a `.p12` and base64-encoded.
- `DEVELOPER_ID_P12_PASSWORD`: the password you set when exporting the `.p12`.
- `NOTARY_API_KEY`: the contents of the `AuthKey_….p8` file for an App Store
  Connect team API key with the Developer role.
- `NOTARY_API_KEY_ID`: that key's ID.
- `NOTARY_API_ISSUER_ID`: the issuer ID shown above your team keys in App
  Store Connect.

With the GitHub CLI, run these from the folder that holds the two files. The
commands without input prompt for the value, which keeps it out of your shell
history.

```sh
base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_P12 --env release
gh secret set DEVELOPER_ID_P12_PASSWORD --env release
gh secret set NOTARY_API_KEY --env release < AuthKey_KEYID.p8
gh secret set NOTARY_API_KEY_ID --env release
gh secret set NOTARY_API_ISSUER_ID --env release
```

The first step stops the run and names any missing secret. It gets only
whether each secret is set, not its value. Each value goes into the environment
of only the step that uses it, after the tests: the certificate and its password
into the keychain step, the three notary values into the notarization step.
The certificate goes into a temporary keychain that the last step deletes
whether the run passes or fails. The key file is deleted when notarization
finishes. The workflow never prints secret values.

### Protect release tags

The workflow runs from the tagged commit, so its own checks can't control who
tags. Anyone who can push a `v*` tag can run an edited workflow with the
`release` environment's secrets. The `main` check catches a mistaken tag, not a
deliberate one. Use repository settings to limit who can tag and to stop tags
moving.

Under **Settings → Rules → Rulesets**, choose **New ruleset → New tag ruleset**
twice. For each, set **Enforcement status** to **Active**, and under **Target
tags** include the pattern `v*`.

1. **Release tags never move.** Select **Restrict updates**, **Restrict
   deletions** and **Block force pushes**. Leave the bypass list empty.
2. **Who can create release tags.** Select **Restrict creations** and add
   yourself, or the Repository admin role, to the bypass list.

They're separate rulesets because a bypass applies to every rule in its
ruleset. A repository admin can still change or disable a ruleset. The rulesets
stop mistakes and other people with write access, not the admin. To approve
each run before it gets the secrets, add yourself as a required reviewer of the
`release` environment.

Keep both rulesets active once they're set up, including while you check them.
[Manual testing](manual-testing.md#release) moves, deletes and leaves behind
test tags only in a disposable repository, and checks this repository's
rulesets by reading them. With the rulesets on, a `v*` tag can't be deleted.
A tag whose run stopped at the version or `main` check stays, and a re-run
checks out the same commit and stops at the same check.

The workflow pins each action to a full commit SHA, with the version in a
comment. To update an action, look up the commit for the new version tag in
that action's repository, check that it's the commit the release points to,
and replace both.

### Cut a release

1. Set `version` in `Sources/PilcrowCore/PilcrowCore.swift` and merge the
   change to `main`.
2. Tag that commit and push the tag.

   ```sh
   git tag v0.1.0
   git push origin v0.1.0
   ```

3. Follow the **Release** run in the Actions tab. When it passes, it leaves a
   draft release on the repository's **Releases** page.
4. Check that the tag still points at the commit named at the top of the
   draft's notes. The `--force` replaces any local copy of the tag with the
   one on GitHub.

   ```sh
   git fetch --force origin tag v0.1.0
   git rev-parse 'v0.1.0^{commit}'
   ```

5. Download the zip from the draft and check it, as described below and in
   [Manual testing](manual-testing.md#release). Edit the notes if you want,
   but keep the commit line. Then choose **Publish release**.

If a run fails before it creates the draft, fix the cause and re-run it from
the Actions tab. A re-run stops if a release for the tag already exists, so
delete the draft first. If the code needs a fix, don't move or reuse the tag.
Delete any draft, set the next version, merge the fix to `main`, and tag the
new version. The old tag stays where it is. Don't disable the rulesets to
remove it.

To check a download, put the zip and its `.sha256` file in one folder and run
`shasum -a 256 -c Pilcrow-0.1.0.zip.sha256`.

Move `Pilcrow.app` to `/Applications` before you open it the first time. macOS
runs a quarantined app opened from Downloads from a temporary, randomized
location (App Translocation), and the MCP setup command that Settings copies
would then point at a path that disappears.
