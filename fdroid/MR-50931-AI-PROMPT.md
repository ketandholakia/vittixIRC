# MR !50931 — prompt for GitLab AI (Duo) — v6 (reproducible build alignment)

Supersedes v5. Change now: recipe builds at `/home/runner/work/vittixIRC/vittixIRC` (matching the GitHub Actions reference builds), pins `ndk: r28c`, strips jni build-id.

Use with GitLab's AI chat (Duo) opened on your fork — **ketandholakia/fdroiddata**.

## 1. Prompt — update the recipe and commit

Copy everything in this section into the AI chat (or paste from the local file `fdroid/fdroiddata/io.github.ketandholakia.virc.yml` so the `binary:` wrap formatting is exact):

---

Update the file `metadata/io.github.ketandholakia.virc.yml` in project **ketandholakia/fdroiddata**, branch **virc-new-app**.

Context: this is the F-Droid build recipe for my app VIRC (fdroid/fdroiddata merge request !50931). To make the builds reproducible against our reference APKs, the build must run at the same path as our Linux build environment (`/home/runner/work/vittixIRC/vittixIRC`), with NDK r28c and the jni build-id stripped. Please get the exact file content from the local repo copy (`fdroid/fdroiddata/io.github.ketandholakia.virc.yml`) and replace the file with it.

Then commit the change to branch `virc-new-app` with the commit message:

`Align build environment for reproducible builds`

Do not modify any other file. When done, reply with the new commit SHA.

---

## 2. After the commit — reply to post on the MR

Once the pipeline is green, post this as a comment on the merge request (fdroid/fdroiddata !50931):

---

@linsui Done — rebuilt the reference APKs in a Linux environment matching F-Droid (same source path, NDK r28c), re-signed them with the release key and re-uploaded to the v1.0.0 release. The recipe now aligns the build path and pins the NDK so the rebuilds should match.

---

## Notes

- The recipe commit `b7b63cfe1425c1c604186f8ee28644aea7a46587` must be pushed to the app repo (GitHub) first.
- The replacement APKs must come from the GitHub Actions workflow `release-apk.yml` (built on ubuntu-24.04) and be signed with the release key before uploading to the release.
