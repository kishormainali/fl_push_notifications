# Spike: native Android handling of data-only pushes

Status: **desk research only. Nothing here was measured on a device.**
Decision gate for Phase 4 of `doc/superpowers/plans/2026-12-06-production-grade-notifications.md`.

## Question

Today a data-only FCM message that arrives while the app is backgrounded or
killed boots a Dart isolate (via `firebase_messaging`) before anything is
shown. Phase 2 moved *display* to native Kotlin, but the *decision to display*
still runs in Dart (`handleBackgroundMessage`). Can the native side handle the
whole thing and skip the isolate for common payloads?

## What `firebase_messaging` 17.1.0 does (read from the pub cache)

- `FlutterFirebaseMessagingService.onMessageReceived` is intentionally empty.
- Delivery goes through `FlutterFirebaseMessagingReceiver`, a
  `BroadcastReceiver` on `com.google.android.c2dm.intent.RECEIVE`.
  - Foreground: dispatches to the main isolate.
  - Background/quit: if a background handler is registered, enqueues
    `FlutterFirebaseMessagingBackgroundService` (a JobIntentService), which
    starts a `BackgroundExecutor` / Flutter engine and runs the Dart callback.
  - It uses `goAsync()` plus a single-thread executor, so the receiver itself
    stays off the main thread.
- If no Dart handler is registered, background messages are dropped.

Consequence: cold-start cost (engine + isolate spin-up) is paid on every
background data message before our code can show anything.

## Options

**A. Second receiver/service that shows natively, then lets the Dart flow
continue.** Register our own receiver for the same action and render from
native using the persisted config (`PushStorage`, `NotificationPresenter`,
`MessageDedupe` already exist natively). Dart would then see the id as already
claimed and skip display.
- Pros: notification visible without waiting on the isolate.
- Cons: broadcast order between two receivers of the same action is not
  something we control reliably (priority applies to ordered broadcasts; FCM's
  delivery to the app's receivers is not documented as ordered). The Dart
  `onBackgroundMessage` hook, badge logic and `cancelKey` retract would have to
  be duplicated or still run in Dart, so two code paths must stay in sync.
  Every behaviour the user customises in Dart (mapping, filtering) would be
  bypassed for native-rendered messages.

**B. WorkManager hop.** Receiver enqueues a work request that renders natively.
- Pros: well-supported background execution.
- Cons: adds scheduling latency, which is the opposite of the goal; expedited
  work has quotas.

**C. Leave as is; document the cost.** Dedupe, text-first display and the
native display path from Phase 1-2 already remove the user-visible
double-notification and image-latency problems. Remaining cost is isolate
cold start.

## Verdict

**Recommend C for now, do not ship A/B in this release.**

Reasons: the gain (skipping engine start) is unmeasured; A splits message
handling across two languages and breaks the "Dart hook decides" contract; and
the correctness gains this release targets (dedupe, atomic badge, consistent
dismissal, retract) do not depend on it.

## What would change the verdict

Measure on real devices (Android 8, 13, 14; low-end and flagship) the time from
FCM receipt to notification visible for a killed app, with and without a
native path. If cold-start p50 exceeds roughly 1 s, or Doze/standby limits make
the isolate start unreliable, revisit option A as an opt-in
(`nativeDataOnly: true`) that only applies when a message carries all display
fields and no Dart hook is registered.

## Not verified

- No timing numbers.
- Receiver ordering between two receivers on the same action.
- Behaviour under Android 14 foreground-service / background-start limits.
