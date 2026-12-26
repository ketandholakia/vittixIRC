# vittixIRC

[![Get it on F-Droid](https://f-droid.org/badge/get-it-on.png)](https://f-droid.org/packages/io.github.ketandholakia.virc/)

A multi-server Flutter IRC client for Android and desktop focused on reliable message delivery, offline continuity, and IRCv3 support.

## Features

- **Messaging Reliability:** Registration-aware connection lifecycle, explicit send states (`sending`, `sent`, `confirmed`, `failed`), failed-message text recovery, UTF-8/grapheme-safe `PRIVMSG`/`NOTICE` splitting, and paced outbound flood control.
- **IRCv3 & History Continuity:**
  - CAP negotiation with SASL authentication (SCRAM-SHA-256 or PLAIN), `message-tags`, `echo-message`, `batch` (nested and concurrent playback), `labeled-response`, and `CHATHISTORY`.
  - IRCv3 `+reply` replies referencing server message IDs, with incoming `+draft/reply` / `reply` tag compatibility and plain-text quote fallback.
  - SQLite persistence (schema v4) with `msgid` deduplication, deterministic `(time, id)` cursor pagination, bounded in-memory buffer windows, per-buffer drafts and cursor restoration, saved scroll anchors, and read markers.
- **Discovery & Organization:**
  - Adaptive phone and tablet multi-pane workspace (`ChatWorkspace`) with bubble and compact IRC row layouts, sender grouping, date separators, and collapsible membership event clusters.
  - Cross-network **Unified Unread & Mentions Inbox**, local message bookmarks, full SQLite history search with jump-to-message, and per-buffer notification rules (all messages, mentions only, muted, custom highlight keywords, and timed snooze).
  - Guided server onboarding with actionable connection diagnostics and bounded LRU media previews with metered-network controls.
- **Connection Security & Background Sessions:** TLS, certificate pinning for self-signed servers, STS policies, secure credential storage, encrypted profile backups, Android foreground keep-alive, and reconnect backoff.

## Architecture

- **`lib/core/`** — Socket transport, IRC parser, UTF-8 byte splitter, CAP/SASL protocol handler, and cancellable paced send queue.
- **`lib/state/`** — `IrcSessionController` delegates to focused [coordinators](lib/state/coordinators/) for incoming protocol dispatch, history and batch playback, outbound delivery and echo confirmation, notification rules, and read state.
- **`lib/services/`** — SQLite storage (v4), history repository, notification/buffer-state stores, and bounded media preview caches.
- **`lib/screens/` & `lib/widgets/`** — Responsive shell, channel/DM sidebar, extracted timeline and member/contact views, inbox, search, and guided server setup with scoped rebuild selectors.
- **`test/` & `integration_test/`** — Unit, widget, migration, and host integration tests using local TCP IRC fixtures and SQLite. The host lifecycle scenarios run through `test/integration_lifecycle_test.dart` as part of `flutter test`.

Loaded message windows default to **300 messages in the active buffer** and **100 in each inactive buffer**. These limits are configurable on `IrcSessionController`; evicted history remains available in SQLite through cursor pagination. Echo tracking and preview caches are bounded separately.

## Prerequisites & Build Setup

- **Flutter SDK:** Use the repository-pinned `.flutter` submodule, which is also used by [Flutter CI](.github/workflows/flutter_ci.yml).
- **Android:** Install the Android SDK and accept its licenses. Use **JDK 17** for the verified Android build setup. Android Studio's bundled Java 25 is incompatible with the current Gradle/Kotlin toolchain.
- **Desktop:** Install the native build tools for your target platform; Windows requires Visual Studio's **Desktop development with C++** workload.

To configure JDK 17 permanently for this project's Gradle builds on Windows, set its actual installation path in `android/gradle.properties`:

```properties
org.gradle.java.home=C:\\Path\\To\\jdk-17
```

Keep this machine-specific path local. Java properties files require escaped backslashes as shown above, or forward slashes (`C:/Path/To/jdk-17`).

For a process-local override instead, use PowerShell before building:

```powershell
$env:GRADLE_OPTS = '-Dorg.gradle.java.home=C:\Path\To\jdk-17'
```

If Gradle downloads stall during IPv6 lookup, append `-Djava.net.preferIPv4Stack=true` to the existing `org.gradle.jvmargs` value. For example:

```properties
org.gradle.jvmargs=-Xmx2048m -Djava.net.preferIPv4Stack=true
```

Use a single `org.gradle.jvmargs` entry and merge any other JVM options you need into that line.

## Getting Started

**Android:** Install from [F-Droid](https://f-droid.org/packages/io.github.ketandholakia.virc/).

**From source (Windows PowerShell):**

```powershell
git clone --recurse-submodules https://github.com/ketandholakia/vittixIRC.git
cd vittixIRC
$env:Path = "$PWD\.flutter\bin;$env:Path"
flutter pub get --enforce-lockfile
flutter devices
flutter run
```

For an existing checkout, fetch the pinned SDK with `git submodule update --init --recursive`. On other platforms, add `.flutter/bin` to your shell's `PATH`.

### Android Debug APK

After configuring JDK 17:

```powershell
cd android
.\gradlew.bat --stop
cd ..
flutter build apk --debug --verbose
```

The APK is written to `build/app/outputs/flutter-apk/app-debug.apk`. The first build may download Gradle, Maven dependencies, and required Android SDK components.

To run on a connected Android device or a running emulator:

```powershell
flutter devices
flutter run -d <android-device-id>
```

The debug APK has been built and smoke-tested on an Android 16 / API 36 emulator.

## Verification

Run the same checks as CI:

```sh
dart format --output=none --set-exit-if-changed .
flutter analyze
flutter test
git diff --check
```

CI runs these checks on pull requests and pushes to `main` / `master`, without an Android build or Gradle downloads. Tests cover registration and SASL, reconnect playback and deduplication, reply/bookmark/search lifecycles, mid-send recovery, bounded buffer eviction and cursor reload, scoped rebuilds, and resource disposal.

## Supported Commands

- `/join #channel [key]`, `/part [#channel]` — Join or leave a channel.
- `/msg <nick> <message>`, `/query <nick>` — Send or open a private conversation.
- `/nick <new_nick>`, `/me <action>` — Change nickname or send an action.
- `/topic [<new topic>]`, `/whois <nick>` — Inspect channel or user information.
- `/identify <password>` — Authenticate with NickServ.
- **Moderation:** `/kick`, `/ban`, `/unban`, `/op`, `/deop`, `/voice`, `/devoice`, `/mode`, `/key`, `/removekey`.

See [command help](lib/core/irc_command_help.dart) for supported arguments.

## License

GPL-3.0-or-later — see [LICENSE](LICENSE).
