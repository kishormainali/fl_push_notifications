# Production-grade notification handling: optimization plan

Target release: 0.3.0. Source: code analysis of 0.2.0 (see CHANGELOG, `doc/NOTIFICATION_COVERAGE.md`).
Order was chosen by the author (no priorities were supplied): correctness first,
then consistency, then new APIs, then the architectural spike.

## Goals
- A push is shown, counted and reported **at most once**, even across process death.
- A notification is never delayed or lost because of its image.
- One display path per platform, with identical features.
- Apps can retract, cancel, inspect and observe notifications.

## Non-goals
- Replacing `firebase_messaging` or `flutter_local_notifications`.
- Scheduled / local-timer notifications, rich custom layouts, Android foreground services.
- Reporting dismissals that happen while the app was never launched again (only replayed on next init).

## Conventions for every task
- TDD: failing test first (Dart `flutter test`, Kotlin JVM tests, Swift package tests).
- Pigeon changes: edit `pigeons/messages.dart`, regenerate (`dart run pigeon --input pigeons/messages.dart && dart format lib/src/messages.g.dart`), commit generated files (CI checks this).
- Each task updates `CHANGELOG.md` (0.3.0 section) and, where behavior per payload changes, `doc/NOTIFICATION_COVERAGE.md`.
- Keep behavior backward compatible; new options default to current behavior unless noted.

---

## Phase 1: Reliability (highest value, low risk)

### 1.1 Persistent, atomic message-id dedupe
**Problem:** `_seen` (background) and `_displayed` (foreground) are in-memory and separate; a redelivery after process death re-alerts and re-increments the badge.
**Change:**
- Pigeon `PushHostApi.claimMessageId(id: String): bool`: native, synchronized, returns false if the id was seen within the last 100 ids / 24 h. Backed by `PushStorage` (Android SharedPreferences `commit`, iOS the shared UserDefaults suite).
- Background handler and `_onForegroundMessage` call it instead of the in-memory sets (keep the in-memory set as a fast path / fallback if the call throws).
- A duplicate no longer increments the badge. Remove the "duplicates included" behavior and its comment.
- Id-less messages keep the generated-id behavior.
**Tests:** Kotlin/Swift storage tests (capacity, TTL, concurrency); Dart `background_handler_test` for duplicate across a simulated isolate restart (fresh `_seen`, same host fake); badge not incremented on duplicate.
**Files:** `pigeons/messages.dart`, `lib/src/background_handler.dart`, `lib/src/push_notifications.dart`, `PushStorage.kt`, `PushHostApiImpl.kt`, iOS `PushStorage.swift`, `PushHostApiImpl.swift`.

### 1.2 Atomic badge counter
**Problem:** Android `BadgeHandler.incrementBadge` is read-then-write across two engines.
**Change:** serialize increment/set with a process-wide lock (Kotlin `@Synchronized` on a shared object, Swift `NSLock` / `OSAllocatedUnfairLock` around the defaults read-modify-write). Optionally `decrementBadge(by)` and a `BadgeConfig.autoDecrementOnTap` (default false).
**Tests:** concurrent increments (N threads) end at N on both platforms.

### 1.3 Delete images after posting (no persistent image cache)
**Problem:** a notification image is used once: Android hands the decoded bitmap to the system in `notify`, and iOS copies the file into a private attachment that the system then moves into its own store. Cache hits are rare (redelivery, same-id `show()`), yet Android never prunes (unbounded growth) and iOS keeps 50 files / 7 days. The Notification Service Extension runs in its own sandbox, so the app's temp-dir cache is not shared with it.
**Change (both platforms):** download to a temp file, use it, delete it as soon as the notification is posted or the post fails.
- Android: `NotificationPresenter` / `PushHostApiImpl.downloadImage` delete the file after `post` (success or failure). `ImageDownloader` drops the URL-keyed cache lookup, and sweeps `.part` and image files older than 1 h from its directory on each download (covers crashes between download and delete).
- iOS: `ImageDownloader` stops reusing cached files (`cachedFile`) and `pruneCache`; `PushHostApiImpl.showNotification` and `PushNotificationService` delete the downloaded file after the attachment copy is made (`NotificationBuilder.attachment(for:)` already copies, so the original is safe to remove). Keep the same 1 h stale sweep. Keep the content sniffing (JPEG/PNG/GIF) and size checks.
- Task 1.4 (text first, image second) downloads once per post, so no cache is needed there either. If the image update fails, the text notification stays and no retry reuses a file.
- The public `downloadImage` Pigeon method returns a path the caller owns; document that the file is temporary (deleted by the 1 h sweep) so callers copy it if they need it.
**Tests:**
- Kotlin `ImageDownloaderTest`: file removed after use; stale sweep removes old files and `.part` leftovers but not fresh ones; no cache hit on a second download of the same URL.
- Kotlin `NotificationPresenterTest`: file deleted when the post succeeds and when it throws.
- Swift `ImageDownloaderTests` / `PushNotificationServiceTests`: remove cache-hit and prune tests, add delete-after-attach and stale sweep tests.
**Trade-off:** a redelivered push re-downloads its image. Accepted; dedupe (1.1) prevents most redeliveries from posting at all.

### 1.4 Text-first, image-second posting
**Problem:** both platforms await the image (up to 10 s) before posting anything.
**Change:** `NotificationPresenter.show` posts the text notification immediately, then downloads the image and re-posts the same id with the picture and `setOnlyAlertOnce(true)` (no second sound). iOS `PushHostApiImpl.showNotification` does the same with the same request identifier. Opt out via `init(imageFirst: false)` for apps that prefer one post. Cancellation / failure leaves the text notification in place (already the failure behavior).
**Tests:** `NotificationPresenterTest` ordering (text posted before loader returns; update only when image arrives; no update on failure); Swift equivalent.
**Risk:** brief visual update on Android; document it.

---

## Phase 2: Consistency

### 2.1 Single Android display path
**Problem:** a foreground `notification`-block message uses `flutter_local_notifications` with a bare channel (`ports_impl.dart` `show`), so no plugin icon, group, buttons or dismiss.
**Change:** `_displayForeground` always calls native `showNotification`; `LocalPort.show` stays only as the fallback when native throws. Apply the FCM `notification` fields the native builder can honor (channel, image, sound on/off via channel, `color`, `tag` mapped to the notification id) and update the "Known gaps" section accordingly.
**Tests:** `push_notifications_test` foreground cases (with/without image, native failure falls back to local); Kotlin builder test for `color`/`tag`.

### 2.2 Replay dismissals that happened while Dart was not running
**Problem:** `DismissBus` drops events when no engine is attached.
**Change:** `DismissReceiver` appends the payload to a bounded (50) queue in storage when there is no listener; `init` drains it through the existing `onDismiss` stream (`getPendingDismissals()` in Pigeon). iOS: `didReceive` for the dismiss action does the same when no engine is attached.
**Tests:** Kotlin queue test (bounded, FIFO, drained once); Dart test that drained items emit on `onDismiss`.

---

## Phase 3: New production APIs

### 3.1 Cancel and inspect
`PushNotifications.cancel(String id)`, `cancelGroup(String groupKey)`, `cancelAll()`, `getActive()` (returns `List<PushMessage>`). Android: `NotificationManager.cancel` with `stableLocalId`, group summary removed when the last child goes; `getActiveNotifications` (API 23+). iOS: `removeDeliveredNotifications` / `getDeliveredNotifications`. Pigeon methods; Dart fakes.

### 3.2 Remote retract
New `init(cancelKey: ...)` (**implemented as opt-in, default `null`**, not `'cancel_id'`, so existing payloads are not reinterpreted; docs use `'cancel_id'` as the example): a data-only push containing that key cancels the notification with that message id (works in background handler and foreground), does not display anything, and still runs the hook. Covers logout, read-on-another-device, expired offers. Document the server payload in the README.

### 3.3 Permission and channel state
- `getPermissionStatus()` (no prompt) returning `PushPermissionStatus`.
- `openNotificationSettings()` (app settings; channel settings on Android 8+ when a channel id is given).
- Android `isChannelBlocked(id)` (importance NONE) so apps can explain why nothing shows.
Android: `NotificationManagerCompat.areNotificationsEnabled`, `getNotificationChannel(id).importance`. iOS: `getNotificationSettings`, `UIApplication.openSettingsURLString`.

### 3.4 Diagnostics stream
`Stream<PushEvent> onEvent` with `received`, `displayed`, `duplicate`, `retracted`, `imageFallback`, `displayFailed` (message id, state, reason). Background-isolate events cannot reach the main isolate live, so they are appended to a bounded native log and drained on init (reuse the queue mechanism from 2.2). Replaces most `debugPrint` diagnostics; keep the prints in debug mode.

---

## Phase 4: Spike (decision gate, not committed work)

**Status:** Phases 1-3 implemented. Phase 4 desk research done, verdict (c): see `doc/NATIVE_ANDROID_DATA_ONLY_SPIKE.md` (no device measurements).

### 4.1 Native Android handling of data-only pushes
**Problem:** every background data-only push boots a Flutter isolate only to read config the native side already persists.
**Question to answer in a throwaway spike:** can the plugin show the notification natively and start Dart only when `hookHandle != null`, without breaking `firebase_messaging`'s own `FlutterFirebaseMessagingService`? Candidates: (a) a higher-priority `FirebaseMessagingService` that forwards to the firebase_messaging service after showing; (b) a `WorkManager` hop; (c) leave as is and document the cost.
**Exit criteria:** measured cold-push latency and memory (adb/Perfetto) before and after on a mid-range device, plus a verdict. Only if it is a clear win and low-risk does it become Phase 5; otherwise record the result in `doc/`.

---

## Rollout
1. Phase 1 as one PR per task (1.1 first; 1.4 last, behind `imageFirst`).
2. Phase 2, then Phase 3 as one PR per task. Pigeon regeneration lands with the task that needs it, never mixed.
3. Update `doc/MANUAL_TEST_CHECKLIST.md` with: kill app then redeliver (1.1), slow image (1.4), foreground notification block (2.1), retract push (3.2), blocked channel (3.3), on real Android 8, 13, 14 and iOS 16, 17.
4. Release 0.3.0 via `tool/check_changelog.sh 0.3.0`.

## Open questions for the maintainer (defaults chosen)
- 1.3: apps that reuse one shared banner image across many pushes lose the cache. If that matters, add an opt-in `imageCache` setting later.
- 1.4 default: `imageFirst` stays `true` (current behavior) for 0.3.0 and flips in 0.4.0 after field feedback. Flip now instead?
- 2.1 drops `flutter_local_notifications` as the normal Android display path but keeps it as dependency (taps, launch details). Acceptable?
- 3.4 event log is bounded to 200 entries; raise if apps need audit-grade delivery records.
