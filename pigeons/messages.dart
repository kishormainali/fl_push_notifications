import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/src/messages.g.dart',
    kotlinOut: 'android/src/main/kotlin/com/kishormainali/fl_push_notifications/Messages.g.kt',
    kotlinOptions: KotlinOptions(
      package: 'com.kishormainali.fl_push_notifications',
    ),
    swiftOut: 'ios/fl_push_notifications/Sources/fl_push_notifications/Messages.g.swift',
  ),
)
enum ImageStyle { none, bigPicture }

/// A button on a notification. Pressing it opens the app and reports [id].
class NotificationAction {
  NotificationAction({required this.id, required this.title});

  String id;
  String title;
}

class NotificationContent {
  NotificationContent({
    required this.id,
    this.title,
    this.body,
    required this.channelId,
    required this.data,
    this.imageUrl,
    required this.imageStyle,
    this.badge,
    required this.extras,
    this.groupKey,
    required this.actions,
  });

  int id;
  String? title;
  String? body;
  String channelId;
  Map<String?, String?> data;
  String? imageUrl;
  ImageStyle imageStyle;
  int? badge;
  Map<String?, Object?> extras;

  /// Notifications with the same key are grouped (Android group + summary,
  /// iOS thread identifier).
  String? groupKey;
  List<NotificationAction> actions;
}

class ChannelConfig {
  ChannelConfig({
    required this.id,
    required this.name,
    this.channelDescription,
    required this.importance,
    required this.playSound,
    required this.enableVibration,
    required this.showBadge,
    this.groupId,
  });

  String id;
  String name;
  String? channelDescription;
  int importance;
  bool playSound;
  bool enableVibration;
  bool showBadge;
  String? groupId;
}

class BackgroundConfigMsg {
  BackgroundConfigMsg({
    required this.defaultChannelId,
    required this.channelKey,
    required this.imageKey,
    required this.titleKey,
    required this.bodyKey,
    required this.imageHttpsOnly,
    required this.autoIncrementOnPush,
    required this.autoClearOnForeground,
    required this.imageFirst,
    this.cancelKey,
    this.hookHandle,
  });

  String defaultChannelId;
  String channelKey;
  String imageKey;
  String titleKey;
  String bodyKey;
  bool imageHttpsOnly;
  bool autoIncrementOnPush;
  bool autoClearOnForeground;

  /// Data key whose value is the message id of a notification to remove (a
  /// data-only "retract" push); null disables retracting.
  String? cancelKey;

  /// When true the notification waits for its image; when false the text is
  /// posted at once and the same notification is updated with the image.
  bool imageFirst;
  int? hookHandle;
}

/// A diagnostics event kept in a bounded native log, so events from the
/// background isolate or from native code reach the main isolate later.
class PushEventMsg {
  PushEventMsg({
    required this.type,
    this.messageId,
    this.detail,
    required this.atMillis,
  });

  String type;
  String? messageId;
  String? detail;
  int atMillis;
}

@HostApi()
abstract class PushHostApi {
  bool isBadgeSupported();
  void setBadgeCount(int count);
  int? getBadgeCount();
  void clearBadge();
  int incrementBadge();
  void createChannel(ChannelConfig c);
  void deleteChannel(String id);
  String? getLastLaunchId();
  void setLastLaunchId(String id);
  void saveBackgroundConfig(BackgroundConfigMsg config);
  BackgroundConfigMsg? loadBackgroundConfig();
  String? consumeLaunchPayload();

  /// Tap payloads of plugin-posted notifications that were dismissed while no
  /// Flutter engine was listening (oldest first, at most 50). Returned once.
  List<String> takePendingDismissals();

  /// Removes the notification with native id [id] (see `stableLocalId`).
  void cancelNotification(int id);

  /// Removes the plugin-posted notifications of group [groupKey] and the
  /// group summary.
  void cancelGroup(String groupKey);

  /// Removes every notification of this app that is still showing.
  void cancelAll();

  /// Tap payloads of the plugin-posted notifications that are showing now.
  List<String> getActivePayloads();

  /// Whether the system lets this app post notifications (Android; iOS
  /// reports true, the status is read from firebase_messaging).
  bool areNotificationsEnabled();

  /// Whether the user turned the Android channel [id] off (importance none).
  bool isChannelBlocked(String id);

  /// Opens the system notification settings, of channel [channelId] when given
  /// and supported (Android 8+).
  @async
  void openNotificationSettings(String? channelId);

  /// Appends diagnostics events (200 kept, oldest dropped).
  void recordEvents(List<PushEventMsg> events);

  /// Returns the logged events, oldest first, and empties the log.
  List<PushEventMsg> takeEvents();

  /// Records [id] as handled. Returns false when it was already recorded
  /// (within the last 100 ids / 24 hours), i.e. the message is a duplicate.
  /// Shared by every engine and survives process restarts.
  bool claimMessageId(String id);

  /// Forgets [id] again, so a redelivery can be handled after a failed show.
  void releaseMessageId(String id);

  /// Looks up the app string named [key] (an Android string resource, or an
  /// iOS `Localizable.strings` entry) and formats [args] into it. Returns
  /// `null` when there is no such string.
  String? resolveLocalizedString(String key, List<String> args);
  @async
  void showNotification(NotificationContent content);
  @async
  String? downloadImage(
    String url,
    int timeoutMs,
    int maxBytes,
    bool httpsOnly,
  );
}

@FlutterApi()
abstract class PushFlutterApi {
  /// A tap on a notification posted by this plugin. [appWasActive] is the
  /// app's state captured natively when the tap was received (it labels
  /// `PushMessage.appState`; Dart's lifecycle may have changed since).
  void onNativeTap(String payload, bool appWasActive);

  /// The user dismissed (swiped away) a notification posted by this plugin;
  /// [payload] is its tap payload.
  void onNativeDismiss(String payload);
}
