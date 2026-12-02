# ChatGPT Swift Release SOP

## Project

- Repository: `GravityPoet/chatgpt-web-desktop`
- GitHub remote: `https://github.com/GravityPoet/chatgpt-web-desktop.git`
- Release branch: `main`
- Package ecosystem: Swift Package Manager / macOS application
- Current macOS support channel: Apple Silicon `arm64` only. Intel/x86_64 and Universal artifacts are not built or published by default.

## Versioning

- Version source: `swift/packaging/Info.plist` (`CFBundleShortVersionString` and `CFBundleVersion`)
- Tag format: annotated `vMAJOR.MINOR.PATCH`
- Release type: stable GitHub Release unless the workflow input selects draft/prerelease
- Release notes: GitHub generated notes plus customer-facing bilingual verification when manually edited
- The pushed `v0.2.8` and `v0.2.9` tags are retained as un-published failed-CI
  candidates. `v0.2.10` remains available as the previous public release;
  `v0.2.11` includes the multiline composer, editing scroll and draft repairs.

## Preconditions

- Clean working tree except intentional release changes.
- `swift/packaging/check-release-readiness.sh --github-secrets GravityPoet/chatgpt-web-desktop` for GitHub/self-signed distribution.
- Local verification: `swift test --package-path swift --no-parallel -Xswiftc -strict-concurrency=complete`, source checks, native arm64 app verification, DMG verification, and native smoke tests.
- GitHub Actions workflow: `.github/workflows/swift-macos-release.yml`, manually dispatched with the exact tag and `distribution=github` for local self-signing.
- Sparkle is disabled for local self-signed releases; Sparkle requires Developer ID distribution.
- Keep the local signing identity pinned when the source is installed on the
  release Mac. A GitHub runner's temporary self-signed identity is not the same
  as the local certificate. If a manual release uses the established local
  signing identity, verify its fingerprint against a signed fixture and the
  installed app before packaging; do not regenerate the certificate or change
  Keychain access controls to make a build pass.
- GitHub branch/tag pushes use the configured SSH remote when available; if SSH
  public-key authentication fails, use the authenticated HTTPS helper
  `git -c credential.helper='!gh auth git-credential' push <https-url> <ref>`
  without changing the repository remote.

## ChatGPT Rust companion release

- The same repository also ships the separate macOS `ChatGPT Rust` Tauri app.
- Version sources: `tauri/package.json`, `tauri/package-lock.json`,
  `tauri/src-tauri/Cargo.toml`, `tauri/src-tauri/Cargo.lock`, and
  `tauri/src-tauri/tauri.conf.json`.
- Rust releases use the disambiguated annotated tag
  `chatgpt-rust-v<MAJOR.MINOR.PATCH>` because the historical `v0.2.x` tag
  namespace belongs to ChatGPT Swift.
- The `chatgpt-rust-v0.2.1` tag is retained as an un-published pre-correction
  candidate; the customer release target is `chatgpt-rust-v0.2.2` after the
  generated `tauri/dist/ChatGPT Rust.app` uniqueness fix.
- The current Rust macOS target is arm64 and macOS 14+; it is released as a
  separately verified self-signed DMG from `tauri/packaging/make-signed-dmg.sh`.
- Rust release assets are uploaded to a separate GitHub Release titled
  `ChatGPT Rust <tag>`; they are not silently mixed into the Swift Release.

## Release commands

```bash
cd <repo-root>
git status --short --branch
swift/packaging/check-release-readiness.sh --github-secrets GravityPoet/chatgpt-web-desktop
git tag -a v<MAJOR.MINOR.PATCH> -m "ChatGPT Swift <MAJOR.MINOR.PATCH>"
git push origin main
git push origin v<MAJOR.MINOR.PATCH>
gh workflow run swift-macos-release.yml --ref v<MAJOR.MINOR.PATCH> \
  -f tag=v<MAJOR.MINOR.PATCH> -f distribution=github \
  -f enable_sparkle=false -f draft=true -f prerelease=false
```

Record the returned Actions run ID and use `gh run watch <run-id> --exit-status`;
do not redispatch when discovery temporarily returns no rows. Verify that the
run's `headSha` is the peeled tag SHA and that the draft contains only the DMG
and checksum. Download both with authentication, verify the disk image and its
mounted app, and compare signing requirements with the last published package.
After that passes, promote the same draft with
`gh release edit <tag> --draft=false --prerelease=false --latest --notes-file <bilingual-notes>`.
Download the exact-tag and README Latest DMG URLs without credentials and
compare their bytes and SHA-256 against the verified draft; the published
package must not change.

For the Rust companion, run from the repository root after the exact source
commit is fixed:

```bash
(cd tauri && npm ci)
(cargo test --locked --all-targets --manifest-path tauri/src-tauri/Cargo.toml)
(cd tauri && npm run build:app)
(cd tauri && ./packaging/make-signed-dmg.sh)
git tag -a chatgpt-rust-v<MAJOR.MINOR.PATCH> -m "ChatGPT Rust <MAJOR.MINOR.PATCH>"
git push origin chatgpt-rust-v<MAJOR.MINOR.PATCH>
gh release create chatgpt-rust-v<MAJOR.MINOR.PATCH> \
  tauri/dist/ChatGPT-Rust-<MAJOR.MINOR.PATCH>-arm64.dmg \
  tauri/dist/ChatGPT-Rust-<MAJOR.MINOR.PATCH>-arm64.dmg.sha256 \
  --title "ChatGPT Rust chatgpt-rust-v<MAJOR.MINOR.PATCH>" \
  --notes-file <rust-notes-file>
```

## Artifacts and verification

- CI build artifact: `swift/dist/ChatGPT Swift.dmg`; public release assets use the established customer names `ChatGPT.Swift.dmg` and `ChatGPT.Swift.dmg.sha256`.
- Local artifacts, when generated: `swift/dist/ChatGPT Swift.zip` and `swift/dist/ChatGPT Swift.dmg`
- Verify with `swift/packaging/verify-app-bundle.sh`, `hdiutil verify`, the
  basename-only checksum generation/check for the public alias, and `gh release view <tag>`.
- Verify `LSRequiresNativeExecution=true` and `LSArchitecturePriority=[arm64]`; the current release channel publishes native Apple Silicon only and does not claim Intel/Universal support.
- Local self-signed `spctl` rejection is expected; codesign integrity and the local/GitHub entitlement allowlist remain required.
- Before publishing a macOS update, compare `codesign -dr -` from the mounted candidate DMG with the previous published DMG. A changed certificate leaf/designated requirement is an identity migration; publish one-time TCC reauthorization guidance and make no silent-continuity claim.
- The isolated local packaging fallback uses the exact candidate commit and
  `CHATGPT_SWIFT_CODESIGN_IDENTITY=<verified-certificate-SHA-1> swift/packaging/make-dmg.sh`.
  Set `CHATGPT_SWIFT_BUILD_NUMBER` above the last public build when testing or
  publishing a manual update, verify mounted metadata, and stage only the
  public DMG and its basename-only checksum. Do not use the fallback to bypass
  a failed source, package, or applicable runtime check.
- For Rust, verify the arm64 DMG with `hdiutil verify`, strict codesign, the
  `local.chatgpt-rust.tauri` bundle ID, and the installed arm64 process/app gate.

### Swift v0.2.11 release record (2026-12-02)

- Public [v0.2.11 release](https://github.com/GravityPoet/chatgpt-web-desktop/releases/tag/v0.2.11), commit `78837cdeb1d38216d5cc325185d90887be64de8d`, [Actions run 46824005607](https://github.com/GravityPoet/chatgpt-web-desktop/actions/runs/46824005607). Both Swift suites, native smoke, and the mounted arm64 DMG verification passed.
- `ChatGPT.Swift.dmg`: 2,025,980 bytes, SHA-256 `47436e346305e70044d79a5fb596318769f956828d80ab8b5592391f1792b475`. Anonymous exact-tag and Latest downloads matched the verified draft. The only other attachment is `ChatGPT.Swift.dmg.sha256`.
- The self-signed, non-notarized public build changes the certificate from v0.2.10; bilingual notes disclose possible first-open confirmation and one-time feature reauthorization. Sparkle updates remain disabled for this distribution. The same source was rebuilt and verified on the release Mac with the existing local signing identity.

## Rollback and fuse conditions

- Before tag push: amend or revert the release commit and remove only the unpushed local tag.
- After tag push: do not rewrite the tag; create a corrective commit and a new patch tag. A published release is never overwritten.
- For a published-package regression, keep both tags and download the last
  verified package from its exact release page instead of `/releases/latest`.
  Do not replace a locally signed installation with the hosted self-signed
  package solely to roll back; use the verified local installer backup when
  preserving that Mac's permission identity.
- Stop if the target tag or release exists at a different commit, required credentials are unavailable, or any release gate fails.
- If a draft release exists at the exact commit, rerun the same tag only; do not replace a published release.
- Swift and Rust use independently verified tags/releases. Their tags may point
  to different commits when one product needs a product-specific corrective
  patch; stop only when an artifact's source SHA does not match its own tag, or
  when a synchronized companion commit was explicitly intended.

## Failure ledger

| Date | Version/Tag | Command | Error signature | Root cause | Fix | Prevention |
| --- | --- | --- | --- | --- | --- | --- |
| 2026-12-02 | v0.2.11 dispatch observation | `gh workflow run … --ref v0.2.11` followed by `gh run list --branch v0.2.11` | Dispatch returned a run URL, but the list gave empty input to JSON parsing and zsh rejected assignment to `status` | The just-created run was not visible through the list query; `status` is a reserved zsh parameter | Watched the returned run ID `46824005607` directly; the original exact-tag run passed without redispatch | Extract the run ID from dispatch output and use `gh run view` or `gh run watch`; an observation error is not a dispatch failure |
| 2026-12-02 | v0.2.11 release-tree preflight | `git rev-parse "$baseline:swift/Sources"` in zsh | `bad substitution` before packaging | zsh parsed the colon after the unbraced shell variable as a parameter modifier | Used system Bash and `git rev-parse "${baseline}:${file}"`; the runtime, test, and dependency trees matched the verified baseline | Brace shell variables immediately preceding Git object-path colons |
| 2026-12-02 | v0.2.11 signing preflight | `codesign -d --extract-certificates <prefix> <fixture>` | `<prefix>: No such file or directory` despite the disposable executable being signed | The optional certificate output prefix must be attached to the option | Used `codesign -d --extract-certificates=<prefix> <fixture>` and checked the leaf fingerprint against the installed app | Compare the embedded leaf certificate, not a substring of an inferred designated requirement |
| 2026-12-02 | v0.2.11 preflight | `CHATGPT_SWIFT_KEEP_TRANSIENT_APP=1 swift/packaging/make-app.sh` | `ChatGPT Rust Local Code Signing: no identity found` after Swift compilation | A temporary diagnostic keychain was initially the only user search-list entry. A subsequent attempt also failed, while the same login identity was later found and signed an isolated Mach-O by its certificate fingerprint; the second failure's exact cause was not established | Restore the saved search list, prove signing on a disposable executable with the existing certificate, verify the embedded leaf, and pass the fingerprint explicitly to packaging | Check the user search list and actual signing before the release build; keep keys, trust and access controls unchanged |
| 2026-12-02 | v0.2.11 keychain restore | `mapfile -t keychains` from the default shell | `zsh: command not found: mapfile` before any restore write | `mapfile` is a modern Bash builtin, not a feature of zsh or the system Bash 3.2 | Use `/bin/bash` with a `while IFS= read -r` loop and compare the readback to the saved list | Keep macOS recovery snippets compatible with the interpreter that actually executes them |
| 2026-12-01 | v0.2.10 tag push | `git -c remote.origin.pushurl=https://github.com/GravityPoet/chatgpt-web-desktop.git -c credential.helper='!gh auth git-credential' push origin refs/tags/v0.2.10` | Privacy guard previously blocked a direct-URL tag push; remote-name push passed | The configured remote-name path is required by the local tag ancestry/privacy probe when SSH is replaced with HTTPS | Push the tag through `origin` with a scoped HTTPS `pushurl`; verify the annotated object and peeled commit | Preserve the configured SSH remote and use only a scoped `pushurl` override for HTTPS fallback |
| 2026-12-01 | v0.2.9 hosted workflow `46512445379` | `Verify release artifacts` → `shasum -a 256 "$dmg_path" > "${dmg_path}.sha256"` followed by `cd "$(dirname "$dmg_path")" && shasum -a 256 -c ...` | `shasum: dist/ChatGPT Swift.dmg: No such file or directory` | The manifest was generated with the repository-relative path `dist/ChatGPT Swift.dmg`; verification then changed into `dist`, so the manifest resolved `dist/dist/ChatGPT Swift.dmg` | Generate and verify both CI checksum manifests from their artifact directory with basename-only paths; keep `v0.2.9` immutable/unpublished and bump the customer target to `v0.2.10` | Every release checksum gate must verify a freshly generated basename-only manifest from the same directory used for public upload |
| 2026-12-01 | v0.2.9 tag push | `git -c credential.helper='!gh auth git-credential' push https://github.com/GravityPoet/chatgpt-web-desktop.git refs/tags/v0.2.9` | Privacy pre-push blocked the tag push and listed historical fixture paths | The privacy hook's tag ancestry scan treats a direct HTTPS URL invocation differently from the configured remote-name path | Retry the exact tag through `origin` with a temporary `remote.origin.pushurl` HTTPS override and the `gh auth git-credential` helper; privacy guard passed without `--no-verify` or remote-config mutation | When SSH is unavailable, use the configured remote name plus a scoped HTTPS `pushurl` for tag pushes; verify annotated tag object and peeled commit afterward |
| 2026-12-01 | v0.2.8 hosted workflow `46503575247` | `swift test` on `macos-15` | `BrowserPageScriptIntegrationTests.testWorkComposerSurfaceFixOnlyAddsVisibleBoundary` returned `XCTUnwrap failed` for `positionVisibility`; `ToolbarLayoutTests.testActualToolbarGeometryAcrossWindowWidthsAndStatuses` measured `242.0 > 240.0` | The Work composer test read a newer CSS computed-style property as a Swift string even when the hosted WebKit did not expose it; AppKit's native profile button expanded 2 points beyond the 240-point constraint on the hosted runner | Guard the assertion with a capability check and lower the production profile-button cap to 238 so the hosted native metric remains within the 240-point contract; bump the customer Swift target to `v0.2.9` without moving `v0.2.8` | Release UI tests must gate optional WebKit CSS properties with `CSS.supports`; AppKit toolbar constraints need margin for documented native intrinsic metrics and a fresh hosted run before tagging |
| 2026-12-01 | chatgpt-rust-v0.2.2 / Swift latest URL audit | `gh release list` after Rust release | Rust `chatgpt-rust-v0.2.2` temporarily became `latest`, while the repository README's `latest/download/ChatGPT.Swift.dmg` URL targets a Swift-only asset | GitHub's latest-release metadata follows release metadata/creation order across the shared repository, while Swift and Rust are separate releases | Publish the corrected Swift stable release and explicitly verify/set it as `latest`; verify both the exact tag URL and the repository latest endpoint with the Swift asset allowlist | Multi-product repositories must audit `latest` after every release and use explicit product/tag URLs when a product's asset names are not shared |
| 2026-12-01 | chatgpt-rust-v0.2.1 pre-tag | `npm run install:local` | `local.chatgpt-rust.tauri is not unique ... tauri/dist/ChatGPT Rust.app` | The Rust installer removed the generated `target` bundle but not the generated `dist` app left by the DMG builder | Remove only the generated `tauri/dist/ChatGPT Rust.app` from LaunchServices and disk before/after installing the canonical `/Applications` app; bump the customer Rust candidate to `0.2.2` and keep `chatgpt-rust-v0.2.1` un-published | Generated app bundles in repository `dist` directories must be treated as staging artifacts and excluded before the uniqueness gate |
| 2026-12-01 | v0.2.8 / chatgpt-rust-v0.2.1 tag push | `git push ... refs/tags/...` | `隐私保护已拦截 pre-push` with historical commit fixture paths | The privacy hook's new-tag ancestry probe used stale tracking ancestry while validating a tag push | Refresh `refs/remotes/origin/main` and retry the exact tag push through the configured remote name; no history rewrite or hook bypass was used | For new tags, refresh tracking refs immediately before push and preserve the privacy hook; never use `--no-verify` |
| 2026-11-30 | chatgpt-rust-v0.2.1 pre-tag | `(cd tauri && cargo test --locked --all-targets)` | `could not find Cargo.toml in .../chatgpt-web-desktop/tauri` | The Tauri package's Cargo manifest is under `tauri/src-tauri/`, while the SOP command used the npm package directory as the Cargo working directory | Run `cargo test --locked --all-targets --manifest-path tauri/src-tauri/Cargo.toml`; keep `npm` commands in `tauri/` | Release commands must use the explicit `tauri/src-tauri/Cargo.toml` manifest path; do not assume the npm workspace root is the Cargo root |
| 2026-11-30 | v0.2.8 arm64 pre-tag | `CHATGPT_SWIFT_KEEP_TRANSIENT_APP=1 ./packaging/make-app.sh` | `error: binary contains unsupported architectures (x86_64 arm64): .../Sparkle.framework/.../Sparkle` | SwiftPM resolved Sparkle 2.9.6 as the vendor's Universal macOS XCFramework slice even though the main app was built with `--arch arm64` | Thin only Mach-O files inside the staged Sparkle framework to arm64 before signing, then run the strict whole-bundle architecture verifier | An arm64 main executable is insufficient: verify every embedded executable and reject any extra architecture before DMG creation |
| 2026-08-25 | v0.1.2 | `git ls-remote origin` | `Could not resolve hostname ssh.github.com` | Current sandbox network/DNS could not reach the SSH remote | Rerun network-dependent GitHub operations with approved external execution and verify the remote SHA afterward | Treat sandbox DNS failure as an execution-environment issue; do not infer repository or tag state from the failed read |
| 2026-08-25 | v0.1.2 | `gh auth status` | `The token in default is invalid` | Local gh token is stale; SSH remote credentials may still be usable | Prefer authenticated repository remote or refresh gh auth before release API operations | Check both SSH push capability and gh API authentication before attempting a GitHub Release |
| 2026-08-25 | v0.1.2 | `swift test --no-parallel -Xswiftc -strict-concurrency=complete` | `error opening .../.cache/clang/ModuleCache ... Operation not permitted` | The restricted execution sandbox blocked Swift's user-level compiler cache | Rerun the same release gate with approved external execution and retain the successful output | Keep Swift build/test gates outside the restricted cache boundary when the environment denies user cache writes |
| 2026-08-25 | v0.1.2 | `git add docs/RELEASE_SOP.md` from `swift/` | `pathspec 'docs/RELEASE_SOP.md' did not match any files` | The checkout root is the parent of the Swift package directory | Use `git add ../docs/RELEASE_SOP.md` from `swift/`, or run Git commands from the repository root | Resolve `git rev-parse --show-toplevel` before composing release-relative paths |
| 2026-08-25 | v0.1.2 | `git push origin main` | `privacy check failed ... docs/RELEASE_SOP.md ... local user paths` | The SOP contained a machine-specific absolute checkout path | Replace it with the generic `<repo-root>` placeholder and amend before retrying | Never commit local filesystem paths, usernames, or runtime metadata in release documentation |
| 2026-08-25 | v0.1.2 | GitHub Actions Intel `swift build -c release --arch x86_64` | `compiler is unable to type-check this expression in reasonable time` at `BrowserWindowController.swift:294` | The large diagnostic tuple array relied on slow architecture-dependent type inference | Add an explicit `[(String, String)]` annotation, validate x86_64 locally, and publish the corrective patch as `v0.1.3` without moving `v0.1.2` | Require a real Intel release build before tagging; never retarget a pushed release tag |
| 2026-08-25 | v0.1.3 | GitHub Actions Intel Smoke after universal build | No output after `Build complete!`; job canceled at 21m10s while still in `make-app.sh` | CI local signing attempted to use the runner login Keychain and blocked after compilation | Use a runner-scoped temporary unlocked Keychain with a known partition-list password; clean it after Swift packaging; publish as `v0.1.4` without moving `v0.1.3` | Never depend on an interactive login Keychain for CI self-signing; probe the signing helper under `GITHUB_ACTIONS=true` before release |
| 2026-08-25 | v0.1.4 | CI Keychain probe shell wrapper | `zsh: read-only variable: status` | The zsh wrapper used the reserved `$status` variable name | Use `exit_code` for captured command status and rerun the probe | Avoid zsh special variable names in release diagnostics |
| 2026-08-25 | v0.1.4 | GitHub Actions Intel Smoke after universal build | No output after `Build complete!`; cancellation left an orphan `security` process | CI `security add-trusted-cert` can block on the runner even with a temporary keychain; system trust is not required for local CI codesigning | Skip trust-store mutation for CI keychains and publish as `v0.1.5` without moving `v0.1.4` | Keep CI self-signing limited to an isolated keychain/import/partition-list flow; never mutate interactive trust settings in headless runners |
| 2026-08-25 | v0.1.5 | CI self-signing helper probe | `failed to create local code signing identity` after skipping trust-store mutation | `security find-identity -p codesigning` requires a trusted certificate and is not a valid presence check for an intentionally self-signed CI certificate | Use `security find-certificate` for CI import verification, then prove the actual signed app with `verify-app-bundle.sh` and x86_64 Smoke | Separate certificate/key presence from Gatekeeper trust; require an artifact-level signing gate for self-signed CI releases |
| 2026-08-25 | v0.1.5 | Installed app launch review on macOS 27 ahead of macOS 28 | macOS reported that a bundled component may not open in the next major macOS | A universal app had no explicit native-execution launch policy, so Launch Services could select a translated Intel path on Apple silicon | Add `LSRequiresNativeExecution=true` with `LSArchitecturePriority=[arm64,x86_64]`, enforce both keys in the bundle verifier, and confirm the installed process is ARM64 | Treat native-launch metadata and a real installed-process architecture check as release gates for every universal build |
| 2026-08-25 | v0.1.6 | CI self-signing cleanup after local simulation | Later local signing failed with `ChatGPT Rust Local Code Signing: no identity found` because the previous CI keychain remained as the only search-list entry | Restore the saved user keychain search list before deleting the runner keychain in both success and failure cleanup paths | Restore the list atomically in `make-app.sh`, then rerun CI simulation and local installation as separate gates | Never leave a temporary CI keychain or a changed keychain search list behind after a packaging run |
| 2026-08-25 | v0.1.7 | GitHub Actions arm64 `Build signed DMG with Sparkle configuration` | `diskutil image create from`: `Unknown option '--volumeName'` on the Xcode 16.4 macOS 15 runner | `diskutil` exposes an incompatible option set across macOS releases even though its help command succeeds | Use the stable `hdiutil create -volname ... -srcfolder ... -format UDZO` path and verify/mount with `hdiutil` | Do not infer `diskutil` option compatibility from help availability; run a real DMG create/verify gate on the target runner |
| 2026-08-25 | v0.1.7 | GitHub Actions rerun after DMG fix | User reported no GitHub Actions quota; the in-progress run was canceled and did not publish an asset | Remote runner capacity was unavailable for this release window | Build, verify, checksum, and upload the DMG from the local macOS host using the same signed packaging scripts | Keep a documented local-release fallback that still requires DMG verification, checksum matching, and a downloaded-asset recheck |
| 2026-08-25 | v0.1.8 | `./script/check-source.sh` from the repository root | `zsh: no such file or directory: ./script/check-source.sh` | The source-check script is scoped to the `swift/` package, while the command was first run one directory above it | Reran from `swift/` and completed source and shell checks successfully | Resolve the package root before invoking platform-specific release scripts |
| 2026-08-25 | v0.1.8 | `./packaging/verify-app-bundle.sh "dist/ChatGPT Swift.app"` after `make-app.sh` | `error: incomplete app bundle: dist/ChatGPT Swift.app` | `make-app.sh` removes its transient `.app` after creating the ZIP unless `CHATGPT_SWIFT_KEEP_TRANSIENT_APP=1` is set | Used `make-dmg.sh`, which keeps the bundle through DMG verification, and verified the mounted DMG instead | Treat the `.app` lifecycle flag as part of the packaging command; verify the archive or mounted DMG when the default build cleans staging output |
| 2026-08-25 | v0.1.8 | `git add ...` in the restricted execution sandbox | `fatal: Unable to create .../.git/index.lock: Operation not permitted` | The sandbox denied writes to the Git index even though the working tree was writable | Reran the identical scoped staging/commit command with approved external execution; the privacy guard and commit completed | Run Git index/tag/push writes through an approved external execution path when the sandbox denies `.git` mutations |
| 2026-08-25 | v0.1.8 | `shasum -a 256 <absolute-path>/ChatGPT.Swift.dmg > ChatGPT.Swift.dmg.sha256` followed by public download verification | Downloaded checksum file referenced the build host's temporary absolute path | The checksum was generated from outside its upload directory, so `shasum -c` validated the local source path instead of the downloaded asset | Regenerated the checksum from the staging directory with a basename-only entry, replaced only the checksum asset, and verified it in a fresh download directory | Always generate release checksum files from the asset staging directory and run `shasum -c` against a freshly downloaded copy before declaring the release complete |
| 2026-08-25 | v0.1.8 | `gh release create ... --latest=false` | GitHub kept v0.1.7 as the Latest release after v0.1.8 was published | The manual fallback command explicitly disabled the Latest marker even though this was the stable replacement release | Ran `gh release edit v0.1.8 --latest` and verified the release list now selects v0.1.8 | Stable manual releases must mark the new patch as Latest unless the requester explicitly asks for a non-latest fallback build |
| 2026-08-25 | v0.1.8 | `gh release view v0.1.8 --json ...,isLatest,...` | `Unknown JSON field: "isLatest"` | This gh version exposes the Latest marker on `gh release list`, not `gh release view` | Reran `release view` with supported fields and checked `release list --json tagName,isLatest` separately | Keep command-specific gh JSON field sets and use `release list` for Latest status |
| 2026-08-25 | v0.1.9 | Cookie import pruning after the v0.1.8 fix | The low-value-cookie cleanup path could also delete the four app-managed rejection cookies, allowing a consent prompt to return after a large import | Preserve only managed ChatGPT rejection cookies during pruning, add an origin-boundary test, and publish the corrective patch as v0.1.9 without moving v0.1.8 | Treat app-managed consent state as protected product state even when pruning non-essential cookies; test import cleanup and consent persistence together |
| 2026-10-01 | v0.2.1 candidate | `swift test --package-path swift --no-parallel -Xswiftc -strict-concurrency=complete` | `sandbox_extension_issue_file failed for : 2 (No such file or directory)` while the command exited 0 and all 144 tests passed | The macOS test harness emitted a non-fatal sandbox diagnostic during the release suite; no test failure or artifact gate failure followed | Retained the exact warning in release evidence and continued because the command exit code and every test suite passed | Treat the suite exit code and per-suite failure counts as the release gate; preserve this diagnostic for future harness investigation instead of masking it |
| 2026-10-01 | v0.2.1 candidate | GitHub Actions run `36808561928` and retry `36809204700` | Intel `swift test --arch x86_64` exited with unexpected signal code 4 when `BrowserNavigationNoticeIntegrationTests.testCredentialAndHTTPFailuresAreDistinctAndRedacted` started | Two independent Intel runs reproduced a process-level crash before the test assertion; the test passed a credentialed `https://` URL directly into WebKit's network-auth path | Move the policy fixture to `notice-test://` while retaining embedded-credential and redaction assertions, bump the corrective release to v0.2.2, and require a fresh Intel workflow | Keep security-policy tests on local fixture schemes; use real network URLs only in tests whose network path is the subject under test |
| 2026-10-01 | v0.2.2 candidate | GitHub Actions run `36810085646` | Intel `swift test --arch x86_64` still exited with unexpected signal code 4 at the same policy test after moving to `notice-test://` | Direct top-level `webView.load` on the fixture still entered an Intel WebKit path that terminated the test process before the assertion | Navigate from the already loaded local fixture via JavaScript so the real navigation-policy delegate is exercised without a direct top-level load; bump the corrective release to v0.2.3 | Keep policy-only navigation tests inside a loaded local document and reserve direct top-level loads for tests that specifically exercise loading behavior |
| 2026-10-01 | v0.2.3 candidate | GitHub Actions run `36811333441` | Intel UI tests reported 30x31 toolbar buttons instead of 28x28 and retained 3px/4px popover shell CSS values | AppKit button intrinsic metrics and WebKit popover UA chrome differ on the Intel/macOS 15 runner; behavior tests still passed | Use fixed-size toolbar button intrinsic metrics and accept the documented WebKit shell variants while keeping selection, placement, focus and click assertions strict; bump the corrective release to v0.2.4 | Verify desktop geometry on both architectures and distinguish platform metrics from functional interaction regressions |
| 2026-10-01 | v0.2.4 candidate | GitHub Actions run `36812586234` | Intel toolbar tests still measured 30x31 buttons after intrinsic-size overrides | `NSToolbarItem` automatic measurement ignored the button intrinsic override on the Intel AppKit path; local geometry only passed after a fixed-size container constrained both item and button | Wrap every toolbar button in an explicit fixed-size container, validate local geometry, and bump the corrective release to v0.2.5 | Treat toolbar item measurement as a container contract; test the actual mounted button and its parent bounds on both architectures |
| 2026-10-01 | v0.2.5 candidate | `swift test --package-path swift --no-parallel -Xswiftc -strict-concurrency=complete` | `BrowserDataBoundaryIntegrationTests.testSensitiveFileWriterUsesPrivateModeAndAtomicBytes` failed with `mktemp ... Operation not permitted` twice | Foundation atomic and complete-file-protection options both attempted protected temporary-file creation inside the macOS test directory | Keep the app-generated unique temporary URL, write directly, set explicit 0600 permissions, then use the existing atomic replace/move commit boundary | Avoid Foundation temporary-file options when the surrounding operation already owns a unique temporary path; retain 0600 permission and replacement verification |
| 2026-10-01 | v0.2.5 candidate | GitHub Actions run `36814249920` | Intel toolbar tests still measured 30x31 buttons despite intrinsic-size and parent-container attempts | Intel AppKit resized the `NSButton` after layout, so container constraints alone did not control the final frame | Clamp `FixedToolbarButton.setFrameSize` to its declared target size and bump the corrective release to v0.2.6 | Protect cross-architecture toolbar geometry at the control frame boundary and verify positions as well as sizes |
| 2026-10-01 | v0.2.6 candidate | Local arm64 toolbar geometry | An intermediate wrapper-container experiment changed arm64 toolbar placement | AppKit's native stack layout already positions direct buttons correctly on arm64; only Intel needs the frame clamp | Keep direct buttons in the stack and compile the frame clamp under `arch(x86_64)`; retain dual-architecture CI validation | Scope AppKit compatibility shims to the architecture that exhibits the measurement defect and avoid changing the native arm64 layout path |
| 2026-10-01 | v0.2.6 candidate | `ToolbarLayoutTests.testActualToolbarGeometryAcrossWindowWidthsAndStatuses` | Narrow 900px fixture still overflowed by 16px while the loading/status item used the previous 128px cap | The compact status label and Intel-compatible action metrics consumed the remaining titlebar width | Reduce the status maximum width to 112px; text remains middle-truncated and the loading/action controls stay inside the narrow fixture | Keep status width bounded by the narrowest supported toolbar and recheck loading/error/challenge states, not only the quiet page state |
| 2026-10-01 | v0.2.6 candidate | GitHub Actions run `36816648768` | macOS 15 arm64/Intel UI tests reported native 30x31 button metrics and a small trailing titlebar coordinate inset | AppKit's platform intrinsic metrics are valid native behavior and did not indicate button overlap or functional interaction loss | Keep native button layout, bound the status width, and make geometry tests assert non-overlap plus bounded platform metric variants; bump the corrective release to v0.2.7 | Do not force undocumented AppKit intrinsic sizes in production; validate functional geometry invariants with explicit platform tolerance |
| 2026-10-01 | v0.2.5 candidate | `git ls-remote origin refs/tags/v0.2.5` / `git push origin main` | `SSH public-key authentication failed` | The configured SSH remote lost usable key authentication while the authenticated `gh` API session remained available | Use `gh auth setup-git` and a one-command HTTPS remote override for the authorized Git push; preserve the repository remote setting | Check SSH and `gh` auth separately before release writes; if SSH fails but `gh` is authenticated, use the bounded HTTPS helper path instead of retrying SSH |
| 2026-10-01 | v0.2.1 candidate | `swift test --arch x86_64 --filter BrowserNavigationNoticeIntegrationTests.testCredentialAndHTTPFailuresAreDistinctAndRedacted` on the local Apple Silicon host | `The bundle “ChatGPTSwiftWebIntegrationTests” couldn’t be loaded because it doesn’t contain a version for the current architecture` | The local host cannot execute the x86_64 test bundle without Intel execution support | Use the repository's Intel GitHub runner as the authoritative x86_64 runtime gate and retain the local probe as an explicit limitation | Check host architecture/runtime support before treating local cross-architecture test attempts as evidence |
| 2026-10-01 | v0.2.1 candidate | `gh run view 36808561928 --repo GravityPoet/chatgpt-web-desktop --json status,conclusion,jobs` | `TLS handshake timeout` while querying the GitHub Actions run | The API observation request timed out; the run state was later retrieved successfully without restarting the run | Retry the read once after a bounded delay and preserve the run ID; never infer workflow failure or start a duplicate mutation from a transport timeout | Keep GitHub transport failures separate from workflow conclusions and use the exact run ID for recovery |
| 2026-10-01 | v0.2.7 | `shasum -a 256 -c tag.sha256` in a temporary download directory | `ChatGPT.Swift.dmg: FAILED open or read` because the downloaded file was named `tag.dmg` | The checksum correctly records the public asset basename while the verification wrapper used an arbitrary local filename | Recreated the downloaded file under `ChatGPT.Swift.dmg` and reran `shasum -c` successfully | Preserve the public asset basename when downloading checksum pairs; verify both tag and latest URLs with the exact attached filename |
| 2026-10-01 | v0.2.7 post-publish audit | `codesign -dr -` on v0.1.9 and v0.2.7 mounted DMGs | Same bundle ID and self-signed authority, but certificate leaf/designated requirement changed from `7b9a72aaffea7943e1c5919715309d42d7a51e4d` to `01304a72cddbadaad05eed92fca75c975e94d9f4` | GitHub-only CI self-signing generates a fresh local certificate when no stable signing secret is supplied | Added explicit TCC reauthorization guidance to the v0.2.7 release body; do not claim silent permission continuity; require a pinned signing identity before the next continuity-sensitive release | Compare designated requirements before the first external publish write and route identity changes through a migration note or stable signing-key setup |
