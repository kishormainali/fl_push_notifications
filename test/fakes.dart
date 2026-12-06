import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:fl_push_notifications/src/config.dart';
import 'package:fl_push_notifications/src/messages.g.dart';
import 'package:fl_push_notifications/src/ports.dart';
import 'package:fl_push_notifications/src/push_message.dart';

class FakeMessagingPort implements MessagingPort {
  RemoteMessage? initial;
  late final onMessageCtl = StreamController<RemoteMessage>.broadcast(
    onListen: touch,
  );
  late final openedCtl = StreamController<RemoteMessage>.broadcast(
    onListen: touch,
  );

  /// Native `onMessageOpenedApp` events sent before Dart installed the
  /// firebase_messaging channel handler. Like the real plugin, the first use
  /// of messaging (or the first listen) installs it and replays them into the
  /// broadcast stream, where they are lost if nobody listens yet.
  final bufferedOpened = <RemoteMessage>[];
  bool handlerInstalled = false;

  void touch() {
    if (handlerInstalled) return;
    handlerInstalled = true;
    final replay = [...bufferedOpened];
    bufferedOpened.clear();
    // Delivered asynchronously, before the first host round trip completes
    // (the real replay precedes the replies of later channel calls).
    scheduleMicrotask(() => replay.forEach(openedCtl.add));
  }

  late final tokenCtl = StreamController<String>.broadcast(
    onListen: () => tokenListens++,
    onCancel: () => tokenCancels++,
  );
  int tokenListens = 0;
  int tokenCancels = 0;

  /// When set, [onTokenRefresh] throws it (e.g. Firebase not initialized).
  Object? tokenRefreshError;
  final registeredCtl = StreamController<String>.broadcast();
  final unregisteredCtl = StreamController<String>.broadcast();
  int initialCalls = 0;
  int registerCalls = 0;
  int unregisterCalls = 0;
  bool failRegister = false;

  /// Whether onRegistered/onUnregistered had listeners at each register call.
  final listenersAtRegister = <(bool, bool)>[];
  bool? presentationAlert;
  Function? backgroundHandler;

  @override
  Future<RemoteMessage?> getInitialMessage() async {
    touch();
    initialCalls++;
    return initial;
  }

  @override
  Stream<RemoteMessage> get onMessage => onMessageCtl.stream;
  @override
  Stream<RemoteMessage> get onMessageOpenedApp => openedCtl.stream;

  /// Value returned by [getToken]; ignored when [getTokenError] is set.
  String? fcmToken = 'tok';
  Object? getTokenError;
  int getTokenCalls = 0;

  /// Successive getAPNSToken results; the last one repeats once exhausted.
  List<String?> apnsResponses = [null];
  int apnsCalls = 0;
  Object? apnsError;

  @override
  Future<String?> getToken() async {
    getTokenCalls++;
    final e = getTokenError;
    if (e != null) throw e;
    return fcmToken;
  }

  @override
  Future<String?> getAPNSToken() async {
    apnsCalls++;
    final err = apnsError;
    if (err != null) throw err;
    final i = apnsCalls - 1 < apnsResponses.length
        ? apnsCalls - 1
        : apnsResponses.length - 1;
    return apnsResponses[i];
  }

  @override
  Stream<String> get onTokenRefresh {
    final e = tokenRefreshError;
    if (e != null) throw e;
    return tokenCtl.stream;
  }

  @override
  Future<void> register() async {
    registerCalls++;
    listenersAtRegister.add((
      registeredCtl.hasListener,
      unregisteredCtl.hasListener,
    ));
    if (failRegister) throw StateError('register failed');
  }

  @override
  Future<void> unregister() async => unregisterCalls++;
  @override
  Stream<String> get onRegistered => registeredCtl.stream;
  @override
  Stream<String> get onUnregistered => unregisteredCtl.stream;
  @override
  Future<NotificationSettings> requestPermission() =>
      throw UnimplementedError();

  /// Returned by [getNotificationSettings].
  AuthorizationStatus authorization = AuthorizationStatus.authorized;
  @override
  Future<NotificationSettings> getNotificationSettings() async =>
      NotificationSettings(
        authorizationStatus: authorization,
        alert: AppleNotificationSetting.enabled,
        announcement: AppleNotificationSetting.notSupported,
        badge: AppleNotificationSetting.enabled,
        carPlay: AppleNotificationSetting.notSupported,
        lockScreen: AppleNotificationSetting.enabled,
        notificationCenter: AppleNotificationSetting.enabled,
        showPreviews: AppleShowPreviewSetting.always,
        timeSensitive: AppleNotificationSetting.notSupported,
        criticalAlert: AppleNotificationSetting.notSupported,
        sound: AppleNotificationSetting.enabled,
        providesAppNotificationSettings: AppleNotificationSetting.notSupported,
      );
  @override
  Future<void> setForegroundPresentation({
    required bool alert,
    required bool badge,
    required bool sound,
  }) async {
    touch();
    presentationAlert = alert;
  }

  @override
  Future<void> subscribeToTopic(String t) async {}
  @override
  Future<void> unsubscribeFromTopic(String t) async {}
  @override
  void setBackgroundHandler(BackgroundMessageHandler handler) {
    touch();
    backgroundHandler = handler;
  }
}

class FakeLocalPort implements LocalPort {
  String? launch;
  int launchCalls = 0;
  void Function(String?)? onTap;
  final shown = <(PushMessage, int)>[];
  Function? bgTap;

  /// When set, `show` records the call and then waits for it to complete.
  Completer<void>? showGate;
  bool failShow = false;

  @override
  Future<void> initialize({
    required void Function(String? payload) onTap,
    required Future<void> Function(NotificationResponse) onBackgroundTap,
  }) async {
    this.onTap = onTap;
    bgTap = onBackgroundTap;
  }

  @override
  Future<String?> launchPayload() async {
    launchCalls++;
    return launch;
  }

  @override
  Future<void> createChannel(PushChannel c) async {}
  @override
  Future<bool> requestAndroidPermission() async => true;
  @override
  Future<void> show(PushMessage m, {required int id}) async {
    shown.add((m, id));
    await showGate?.future;
    if (failShow) throw StateError('local show failed');
  }
}

class FakeHostApi extends PushHostApi {
  String? lastLaunchId;
  String? nativeLaunchPayload;
  final channels = <ChannelConfig>[];
  final deleted = <String>[];
  bool failCreate = false;
  bool failLaunch = false;
  final setLaunchIds = <String>[];
  final savedConfigs = <BackgroundConfigMsg>[];
  BackgroundConfigMsg? storedConfig;
  final shownNotifications = <NotificationContent>[];

  /// Natively remembered message ids; share one instance between hosts to
  /// model a process restart.
  Set<String> claimedIds = <String>{};
  final pendingDismissals = <String>[];

  /// Diagnostics log of the native side.
  final loggedEvents = <PushEventMsg>[];
  int recordCalls = 0;
  @override
  Future<void> recordEvents(List<PushEventMsg> events) async {
    recordCalls++;
    loggedEvents.addAll(events);
  }

  @override
  Future<List<PushEventMsg>> takeEvents() async {
    final out = [...loggedEvents];
    loggedEvents.clear();
    return out;
  }

  final cancelledIds = <int>[];
  final cancelledGroups = <String>[];
  int cancelAllCalls = 0;
  final activePayloads = <String>[];
  bool notificationsEnabled = true;
  final blockedChannels = <String>{};
  final openedSettings = <String?>[];
  @override
  Future<void> cancelNotification(int id) async => cancelledIds.add(id);
  @override
  Future<void> cancelGroup(String groupKey) async =>
      cancelledGroups.add(groupKey);
  @override
  Future<void> cancelAll() async => cancelAllCalls++;
  @override
  Future<List<String>> getActivePayloads() async => [...activePayloads];
  @override
  Future<bool> areNotificationsEnabled() async => notificationsEnabled;
  @override
  Future<bool> isChannelBlocked(String id) async =>
      blockedChannels.contains(id);
  @override
  Future<void> openNotificationSettings(String? channelId) async =>
      openedSettings.add(channelId);

  bool failClaim = false;
  @override
  Future<List<String>> takePendingDismissals() async {
    final out = [...pendingDismissals];
    pendingDismissals.clear();
    return out;
  }

  final releasedIds = <String>[];
  @override
  Future<bool> claimMessageId(String id) async {
    if (failClaim) throw StateError('claim failed');
    return claimedIds.add(id);
  }

  @override
  Future<void> releaseMessageId(String id) async {
    releasedIds.add(id);
    claimedIds.remove(id);
  }

  int badgeIncrements = 0;
  bool failShow = false;

  /// When set, showNotification waits on it before recording.
  Completer<void>? showGate;

  /// Strings returned by [resolveLocalizedString], keyed by loc key.
  final localized = <String, String>{};
  final resolvedKeys = <String>[];
  @override
  Future<String?> resolveLocalizedString(String key, List<String> args) async {
    resolvedKeys.add(key);
    final f = localized[key];
    return f == null ? null : '$f${args.isEmpty ? '' : ' ${args.join(',')}'}';
  }

  @override
  Future<void> saveBackgroundConfig(BackgroundConfigMsg config) async =>
      savedConfigs.add(config);
  @override
  Future<BackgroundConfigMsg?> loadBackgroundConfig() async => storedConfig;
  @override
  Future<void> showNotification(NotificationContent content) async {
    final gate = showGate;
    if (gate != null) await gate.future;
    hostCalls.add('show');
    if (failShow) throw StateError('show failed');
    shownNotifications.add(content);
  }

  bool failIncrement = false;

  /// Order of showNotification / incrementBadge calls.
  final hostCalls = <String>[];

  @override
  Future<int> incrementBadge() async {
    hostCalls.add('increment');
    if (failIncrement) throw StateError('increment failed');
    return ++badgeIncrements;
  }

  final badgeSets = <int>[];
  int badgeClears = 0;
  bool badgeSupported = true;
  int? storedBadge;

  @override
  Future<bool> isBadgeSupported() async => badgeSupported;
  @override
  Future<void> setBadgeCount(int count) async => badgeSets.add(count);
  @override
  Future<void> clearBadge() async => badgeClears++;
  @override
  Future<int?> getBadgeCount() async => storedBadge;

  @override
  Future<void> createChannel(ChannelConfig c) async {
    if (failCreate) throw StateError('create failed');
    channels.add(c);
  }

  @override
  Future<void> deleteChannel(String id) async => deleted.add(id);
  @override
  Future<String?> getLastLaunchId() async {
    if (failLaunch) throw StateError('launch failed');
    return lastLaunchId;
  }

  @override
  Future<void> setLastLaunchId(String id) async {
    lastLaunchId = id;
    setLaunchIds.add(id);
  }

  /// Runs before the reply, modelling a native side that sends live taps
  /// before answering consumeLaunchPayload.
  void Function()? beforeConsumeReply;

  @override
  Future<String?> consumeLaunchPayload() async {
    final p = nativeLaunchPayload;
    nativeLaunchPayload = null;
    beforeConsumeReply?.call();
    return p;
  }
}
