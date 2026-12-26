# MR !50931 — recipe v6: reproducible-build alignment — 2026-10-04

## What happened

- v5 (binary + AllowedAPKSigningKeys) passed ALL CI checks except the new **reproducible-build comparison**: F-Droid rebuilt the APK from source and compared it with our GitHub-release reference — the contents differed (built on Windows → CRLF in a few files, embedded Windows paths in `libapp.so`, native-library build-id/toolchain diffs).
- Fix (this round): rebuild the **reference APKs in a Linux environment matching F-Droid** — via the new GitHub Actions workflow `.github/workflows/release-apk.yml` (ubuntu-24.04, same source path `/home/runner/work/vittixIRC/vittixIRC`, NDK r28c) — and align the recipe so F-Droid's own build runs at the same path (`sudo` + `mv` dance, `ndk: r28c`, jni build-id strip). Mirrors how the reference reproducible Flutter app does it.

## Status

- Commits ready (push pending): `b7b63cf` (workflow), `80293f9` (recipe mirror v6)
- Recipe on GitLab still at v5 — needs re-paste (section 2)
- Release assets still the old Windows-built APKs — need replacing (section 3)

## 1. Recipe v6 (replace on GitLab)

Copy from the local file (exact formatting): `D:\ketan\github\vittixIRC\fdroid\fdroiddata\io.github.ketandholakia.virc.yml` → also at `fdroid\fdroiddata\io.github.ketandholakia.virc.yml`

Key changes vs v5: `sudo` (create `/home/runner/work/vittixIRC`), prebuild/build run inside the moved path `/home/runner/work/vittixIRC/vittixIRC`, `sed` for jni build-id, `ndk: r28c`, commit `b7b63cf…`.

## 2. Steps (or reply "GO" to the agent and it runs 2a–2d)

2a. Push: `git push origin main`
2b. Run the Linux build: `gh workflow run release-apk.yml -R ketandholakia/vittixIRC --ref main` (or Actions tab → Release APK → Run workflow)
2c. When done (~15–25 min): download artifacts, sign with the release key, replace the three release assets (agent can do this).
2d. Paste recipe v6 on GitLab → commit message `Align build environment for reproducible builds` → Commit changes.
2e. CI re-runs (~20 min) → when green, post the reply (section 3).

## 3. Reply for linsui (after CI is green)

```
@linsui Done — rebuilt the reference APKs in a Linux environment matching F-Droid (same source path, NDK r28c), re-signed them with the release key and re-uploaded to the v1.0.0 release. The recipe now aligns the build path and pins the NDK so the rebuilds should match.
```

## 2026-10-04 - Round 6: F-Droid scanner compliance (Dependency metadata block)
- fdroiddata CI 'check apk' runs 'fdroid scanner' on the reference binaries and rejects extra signing blocks: Gradle release builds carry a 'Dependency metadata' block (0x504b4453).
- Fix: removed that block from the v1.0.0 release APKs (v2 signature stays valid; verified with apksigner + apksigcopier copy/verify simulations for all 3 ABIs, remote hashes re-verified after re-upload).
- Future-proofing: GitHub workflow now strips the block after each build (.github/scripts/strip_dependency_metadata.py).
- Next: rerun the full fdroiddata pipeline (retry alone would reuse stale binaries from the previous build artifacts).

## 2026-10-04 17:11 IST - PIPELINE GREEN - submission verification complete
- Pipeline 2910591837: ALL jobs success. 
- fdroid build (retry 16920751137, 17:37 IST): reproducibility verified vs corrected APKs - 'compared built binary to supplied reference binary successfully' + 'allowed signer 8fe1d38d...1a3f' for all 3 ABIs.
- check apk (retry 16921029351, 17:41 IST): scanner found NO problems (no extra signing blocks). Job succeeded.
- Reference APKs on release v1.0.0: hash-verified stripped builds (64408AAE/91D46D5D/7D95857D), signed with release key, scanner-clean, F-Droid copy/verify validated locally.
- Remaining: post reply to linsui on MR !50931. Keep keystore backups safe.
- Kit files: fdroid\fdroiddata\io.github.ketandholakia.virc.yml (v6 recipe = live), .github\workflows\release-apk.yml (build -> sign -> strip), .github\scripts\strip_dependency_metadata.py.

## 2026-10-07 - mezinster static review addressed; pipeline re-green
- mezinster (community static tester) reviewed: all linsui requests confirmed; 2 non-blocking asks + optional screenshots.
- Fixes: changelogs 11/12/13.txt added, description documents link previews/uploads, v1.0.0 tag re-pointed to built commit; app repo commit 585a387.
- Insurance build (GH run 37575316093): byte-identical to release APKs for all 3 ABIs; signatures valid; scanner-clean.
- Recipe bumped to commit 585a387 (GitLab commit 36315205, 'Edit io.github.ketandholakia.virc.yml').
- Full MR pipeline 2922254964: ALL GREEN (fdroid build verify + check apk + all lint jobs). fdroid build job 16999707027 logs compare success for 11/12/13.
- Remaining: post reply to mezinster (draft ready); keystore backup; then wait for F-Droid on-device tester + merge.

## 2026-10-30 - on-device test passed; IP URL parsing fixed locally
- junkerderprovinz tested 1.0.0 (versionCode 13, x86_64) on Android 16: connect/join, topic/names, messaging, notifications, profile persistence and encrypted backup export all passed.
- One real issue found: `UrlHelper.urlRegex` required a letter TLD, so `https://IP:port/cam.png` was linkified as `cam.png` and the preview service did a DNS lookup for that name. With real TLDs such as `.zip`/`.mov` this could be abused.
- Fixed in app repo commit `458f0d4`: IPv4/IPv6 hosts and ports are accepted, the full URL wins as one match, matches starting inside a longer token are rejected, and preview extraction now delegates to `UrlHelper`.
- Added `test/url_helper_test.dart` (12 cases). Full suite: 84/84 passing. Analyzer: 14 pre-existing info-level issues, none in changed files.
- Commit `18e1280` syncs the in-repo recipe copy to `585a387` (matches the live GitLab branch).
- Both commits pushed to GitHub `main` on 2026-10-30 at 23:33 IST (`585a387..18e1280`).
- Current 1.0.0 APKs are unchanged; the fix requires a new build/version to reach F-Droid.
- Reply posted to junkerderprovinz on 2026-10-30 at 23:30 IST (18:00:51Z). Awaiting tester/maintainer response on whether to ship 1.0.0 or cut 1.0.1 before merge.
- linsui replied on 2026-10-31 at 00:40 IST: "Please update it. :)" - proceed with a 1.0.1 release and MR update.

## 2026-10-31 - 1.0.1 released; GitLab recipe update pending
- Tag `v1.0.1` -> `429c7e13e5e5888fa525d97d40f735720c9eba1f`; release workflow run 41163797798 succeeded in 9m39s.
- Downloaded signed APKs and verified: versionCodes 21/22/23, versionName 1.0.1, signer `8fe1d38d139bd106433f6c07fd94f34598b2c48f2dbde912da9af6d382ed1a3f`, apksigner exit 0, no 'Dependency metadata' block.
- GitHub release published: https://github.com/ketandholakia/vittixIRC/releases/tag/v1.0.1 with all three assets.
- Asset SHA-256:
  - `virc-1.0.1-armeabi-v7a.apk`: DDFAF45423A6ED6C168583B544292E15069087823FC0495F77B1FE31820BB6D0
  - `virc-1.0.1-arm64-v8a.apk`: 448808520AF6F3F72DAE7482F60E80C81657563487E24473B7F22C9C254BED80
  - `virc-1.0.1-x86_64.apk`: ADAC21AFC6AB4C3FDEBBF4E423679BAC05D82B145425CBB00FBA9C130ED6B74D
- Recipe updated to 1.0.1 / codes 21-23 / commit 429c7e1; committed and pushed as `a2ab3f1`.
- GitLab fork branch `virc-new-app` is still on 1.0.0. No GitLab credentials are available locally, so the web edit is the remaining step.
- 2026-10-31 23:22 IST: commit f74db87a was created but is empty (0 additions/deletions); the file still reads 1.0.0. Pipeline 3012461270 is running against the unchanged recipe. The web-editor paste did not apply; redo the edit and confirm the diff shows versionName 1.0.1 / code 21-23.
- 2026-10-31 23:59 IST: commit e10d1ba0 "Update VIRC to 1.0.1 (version codes 21-23)" - file now matches the local 1.0.1 recipe (only trailing newline differs). Pipeline 3012551189 is running.
- 2026-11-01 00:21 IST: pipeline 3012551189 SUCCESS (9/9 jobs, 20m45s). fdroid build 1100s; check apk 144s. MR remains open, no conflicts.
- 2026-11-01 00:46 IST: reply posted to linsui on MR !50931. GitLab now reports the MR as `mergeable`; waiting for maintainer merge.

### Next: GitLab web edit

Open: https://gitlab.com/ketandholakia/fdroiddata/-/edit/virc-new-app/metadata/io.github.ketandholakia.virc.yml

Replace the file with: https://raw.githubusercontent.com/ketandholakia/vittixIRC/main/fdroiddata/io.github.ketandholakia.virc.yml

Commit message: `Update VIRC to 1.0.1 (version codes 21-23)`

After the pipeline is green, reply to linsui:

```
@linsui Updated to 1.0.1 (version codes 21-23). The URL parser now handles IPv4/IPv6 hosts and ports, so IP:port links are no longer reduced to the file name; previews use the same parser. The reference APKs were rebuilt in the same Linux environment, signed with the release key and uploaded to the v1.0.1 release. Pipeline: <link>
```

### Draft reply for MR !50931

```
@junkerderprovinz Thanks - that is a really thorough test, and the URL issue is a good catch. You're right: the linkifier only accepted letter TLDs, so the IP:port URL fell back to matching `cam.png` inside the path, and the preview then resolved that as a host. Fixed in `main` (458f0d4): UrlHelper now accepts IPv4/IPv6 hosts with ports, consumes the whole URL as one match, and rejects matches that start inside a longer token; preview extraction now uses the same parser. Added regression tests for the exact IP/port cases plus emails and version strings (suite 84/84 green).

The current 1.0.0 APK is unchanged, so this is not in the build you tested. Since the app has no public installs yet, I would prefer to cut 1.0.1 and update this MR so the first F-Droid release includes the fix. I can do that now unless you or @linsui would rather merge 1.0.0 and take the fix as a follow-up.
```

## 2026-11-14 - LISTED ON F-DROID
- Live listing: https://f-droid.org/packages/io.github.ketandholakia.virc/ - VIRC 1.0.1 (versionCodes 21/22/23), published 2026-11-09, GPL-3.0-or-later.
- MR !50931 merged; submission work is complete. No open reviewer threads.
- README now carries the F-Droid badge and a F-Droid install line; PUBLISHING.md status is "published".
- Open polish item: the listing has no screenshots. Next release should add fastlane/metadata/android/en-US/images/phoneScreenshots/ (2-8 portrait shots) so they ship with the next tagged version.

## 2026-11-16 - 1.0.2 released (metadata-only)
- pubspec 1.0.1+2 -> 1.0.2+3; versionCodes 31/32/33 via VercodeOperation (3*10+1..3).
- Changelogs 31/32/33 added; fastlane phoneScreenshots 1-4 (1080x2400 real captures) ship in this tag.
- Release commit b6d4274 (tag v1.0.2, pushed); recipe commit 06a2a42 updates the in-repo fdroiddata copy.
- GitHub Actions run 43796814558: success. APKs verified: versionName 1.0.2, codes 31/32/33, signer 8fe1d38d139bd106433f6c07fd94f34598b2c48f2dbde912da9af6d382ed1a3f.
- Assets: https://github.com/ketandholakia/vittixIRC/releases/tag/v1.0.2
  - virc-1.0.2-armeabi-v7a.apk  AE969E6A796601C30DBE716A5F0B97FCC88FAE881FB209596E5D5B93B311A7B6
  - virc-1.0.2-arm64-v8a.apk    A1AF809DF2424ACDB507F7383E23E12F252061861DEFE43C953377E253852089
  - virc-1.0.2-x86_64.apk       3BCDAAB3A6C40B08D9C855A6685145C9811B18D767CD93D65726880E981F80EF
- AutoUpdateMode: Version + UpdateCheckMode: Tags -> F-Droid bot opens the 1.0.2 update MR from the tag; listing stays 1.0.1 until that build lands.
- Branded screenshot variants remain in fdroid/screenshots-branded/{purple,blue}; raw captures are what shipped.
