import 'dart:collection';
import 'dart:ui' show CallbackHandle, PluginUtilities;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, visibleForTesting;
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'events.dart';
import 'messages.g.dart';
import 'push_message.dart';

/// FCM background entry point (runs in a background isolate).
@pragma('vm:entry-point')
Future<void> pushBackgroundHandler(RemoteMessage m) =>
    handleBackgroundMessage(m);

/// Local notification background tap entry point. Action buttons are out of
/// scope for v1, so this only logs.
@pragma('vm:entry-point')
Future<void> pushLocalBackgroundTap(NotificationResponse r) async {
  debugPrint('fl_push_notifications: background tap ${r.id} ignored');
}

/// Single builder for native notification content, shared by the background
/// handler and the Android foreground image path.
NotificationContent buildNativeContent({
  required String? messageId,
  required String? title,
  required String? body,
  required String channelId,
  required Map<String, String?> data,
  String? imageUrl,

  /// App icon badge to set with the notification (iOS `content.badge`;
  /// Android `setNumber`, which launchers sum across notifications, so the
  /// background handler passes it on iOS only); null leaves it unchanged.
  int? badge,
  String? groupKey,
  List<NotificationAction> actions = const [],

  /// Android accent color as ARGB (`FCM notification.android.color`).
  int? color,
}) {
  final hasImage = imageUrl != null && imageUrl.isNotEmpty;
  return NotificationContent(
    id: stableLocalId(messageId ?? ''),
    title: title,
    body: body,
    channelId: channelId,
    data: data.map((k, v) => MapEntry<String?, String?>(k, v)),
    imageUrl: hasImage ? imageUrl : null,
    imageStyle: hasImage ? ImageStyle.bigPicture : ImageStyle.none,
    badge: badge,
    groupKey: groupKey,
    actions: actions,
    // Native tap payload uses this as its `id` so taps dedupe by messageId.
    extras: {'messageId': ?messageId, 'color': ?color},
  );
}

/// Builds the native notification content for a data-only [m].
NotificationContent contentFromRemote(
  RemoteMessage m, {
  String imageKey = 'image',
  String titleKey = 'title',
  String bodyKey = 'body',
  required String channelId,

  /// Id to use instead of [RemoteMessage.messageId] (the handler passes a
  /// generated fallback for id-less messages).
  String? messageId,

  /// Badge count to show with the notification.
  int? badge,
}) => buildNativeContent(
  messageId: messageId ?? m.messageId,
  title: m.data[titleKey]?.toString(),
  body: m.data[bodyKey]?.toString(),
  channelId: channelId,
  data: m.data.map((k, v) => MapEntry<String, String?>(k, v?.toString())),
  imageUrl: m.data[imageKey]?.toString(),
  badge: badge,
);

// In-memory duplicate guard: the fast path, and the fallback when the native
// message-id store (`claimMessageId`, which survives process restarts and is
// shared by every engine) cannot be reached.
final LinkedHashSet<String> _seen = LinkedHashSet<String>();
const int _seenCapacity = 50;
// Ids whose display is in progress, so overlapping invocations of the same
// messageId cannot both pass the duplicate check.
final Set<String> _inFlight = <String>{};

/// Clears the in-memory duplicate state, as a fresh background isolate would
/// have it.
@visibleForTesting
void resetBackgroundHandlerState() {
  _seen.clear();
  _inFlight.clear();
}

Future<void> _defaultInitFirebase() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
}

Future<void> Function(RemoteMessage)? _defaultResolveHook(int handle) {
  final cb = PluginUtilities.getCallbackFromHandle(
    CallbackHandle.fromRawHandle(handle),
  );
  return cb as Future<void> Function(RemoteMessage)?;
}

void _remember(String id) {
  _seen.add(id);
  while (_seen.length > _seenCapacity) {
    _seen.remove(_seen.first);
  }
}

/// The message id a retract message asks to remove, or `null` when it is not
/// one (retracting is off, the message has a notification block, or the key
/// is missing or empty).
String? retractTarget(RemoteMessage m, String? cancelKey) {
  if (cancelKey == null || cancelKey.isEmpty || m.notification != null) {
    return null;
  }
  final v = m.data[cancelKey]?.toString();
  return (v == null || v.isEmpty) ? null : v;
}

/// Testable body of [pushBackgroundHandler]. Never throws.
Future<void> handleBackgroundMessage(
  RemoteMessage m, {
  PushHostApi? host,
  Future<void> Function()? initFirebase,
  Future<void> Function(RemoteMessage)? Function(int handle)? resolveHook,

  /// Platform override for tests; defaults to [defaultTargetPlatform].
  TargetPlatform? platform,
}) async {
  // Empty-string ids count as absent. Claim the id before the first await.
  final id = m.messageId;
  final hasId = id != null && id.isNotEmpty;
  var duplicate = hasId && (_seen.contains(id) || !_inFlight.add(id));
  final claimed = hasId && !duplicate;
  var nativeClaim = false;
  final api = host ?? PushHostApi();

  // Diagnostics, written to the native log in one call: this isolate cannot
  // reach the app's `onEvent` stream, which drains the log later.
  final events = <PushEventMsg>[];
  void log(PushEventType t, {String? messageId, String? detail}) =>
      events.add(toEventMsg(t, messageId: messageId ?? id, detail: detail));
  Future<void> flushEvents() async {
    if (events.isEmpty) return;
    final batch = [...events];
    events.clear();
    try {
      await api.recordEvents(batch);
    } catch (e) {
      debugPrint('fl_push_notifications: recording events failed: $e');
    }
  }

  try {
    if (claimed) {
      // The native record outlives this isolate and process, so a redelivery
      // is recognized even when `_seen` is empty again.
      try {
        if (await api.claimMessageId(id)) {
          nativeClaim = true;
        } else {
          duplicate = true;
        }
      } catch (e) {
        debugPrint('fl_push_notifications: claimMessageId failed: $e');
      }
    }
    final config = await api.loadBackgroundConfig();
    final defaultChannel = config?.defaultChannelId ?? 'default';
    final channelKey = config?.channelKey ?? 'channel_id';

    // Id-less messages get one unique fallback id, used for both the
    // notification id and the tap payload id. The same id-less object
    // delivered twice therefore shows twice: there is nothing to dedupe on.
    final effectiveId = hasId ? id : generateMessageId();

    final retract = retractTarget(m, config?.cancelKey);
    if (duplicate) {
      log(PushEventType.duplicate);
    } else if (retract != null) {
      log(PushEventType.received);
      try {
        await api.cancelNotification(stableLocalId(retract));
        log(PushEventType.retracted, detail: retract);
      } catch (e) {
        debugPrint('fl_push_notifications: retract of $retract failed: $e');
      }
    } else {
      log(PushEventType.received);
      // Increment first so a shown notification can carry the running count.
      // Every new message increments, notification-block messages included
      // but not duplicates; a failure only means the notification has no
      // badge. Only iOS puts the count on the notification (`content.badge`
      // is the absolute icon value). On Android `setNumber` is the item count
      // of one notification and launchers sum it across notifications, so the
      // running total lives only in the vendor badge counter.
      int? badge;
      if (config?.autoIncrementOnPush ?? false) {
        try {
          badge = await api.incrementBadge();
        } catch (e) {
          debugPrint('fl_push_notifications: incrementBadge failed: $e');
        }
      }

      // A notification block is displayed by the OS; never display twice.
      if (m.notification == null) {
        final content = contentFromRemote(
          m,
          imageKey: config?.imageKey ?? 'image',
          titleKey: config?.titleKey ?? 'title',
          bodyKey: config?.bodyKey ?? 'body',
          channelId: m.data[channelKey]?.toString().isNotEmpty == true
              ? m.data[channelKey].toString()
              : defaultChannel,
          messageId: effectiveId,
          badge: (platform ?? defaultTargetPlatform) == TargetPlatform.iOS
              ? badge
              : null,
        );
        final empty =
            (content.title ?? '').isEmpty && (content.body ?? '').isEmpty;
        if (empty) {
          debugPrint(
            'fl_push_notifications: data-only message has no title/body',
          );
        } else {
          try {
            await api.showNotification(content);
            // Record only after a successful show so a redelivery can retry.
            if (hasId) _remember(id);
            log(PushEventType.displayed);
          } catch (e) {
            debugPrint('fl_push_notifications: showNotification failed: $e');
            log(PushEventType.displayFailed, detail: '$e');
            if (nativeClaim && id != null) {
              // Let a redelivery try again.
              try {
                await api.releaseMessageId(id);
              } catch (_) {}
            }
          }
        }
      }
    }
    if (claimed) _inFlight.remove(id);
    if (duplicate && hasId) _remember(id);
    await flushEvents();

    final handle = config?.hookHandle;
    if (handle != null) {
      try {
        // Firebase is only needed by the user hook, so init lazily here.
        try {
          await (initFirebase ?? _defaultInitFirebase)();
        } catch (e) {
          debugPrint(
            'fl_push_notifications: Firebase init failed, hook skipped: $e',
          );
          return;
        }
        final hook = (resolveHook ?? _defaultResolveHook)(handle);
        await hook?.call(m);
      } catch (e) {
        debugPrint('fl_push_notifications: background hook failed: $e');
      }
    }
  } catch (e) {
    debugPrint('fl_push_notifications: background handler failed: $e');
  } finally {
    if (claimed) _inFlight.remove(id);
    await flushEvents();
  }
}
