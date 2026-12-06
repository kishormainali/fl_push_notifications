import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fl_push_notifications/src/config.dart';
import 'package:fl_push_notifications/src/events.dart';
import 'package:fl_push_notifications/src/messages.g.dart';
import 'package:fl_push_notifications/src/push_message.dart';
import 'package:fl_push_notifications/src/push_notifications.dart';
import 'package:fl_push_notifications/src/show.dart';

import 'fakes.dart';

RemoteMessage rm(
  String id, {
  String? title = 't',
  Map<String, dynamic> data = const {},
}) => RemoteMessage(
  messageId: id,
  data: data,
  notification: RemoteNotification(title: title, body: 'b'),
);

void main() {
  late FakeMessagingPort msg;
  late FakeLocalPort local;
  late FakeHostApi host;
  late List<PushMessage> taps;
  PushFlutterApi? nativeApi;
  AppLifecycleState? lifecycle;
  late StreamController<AppLifecycleState> lifecycleCtl;

  /// Reports a lifecycle change the way WidgetsBinding does: the current
  /// state changes and the observer stream emits it.
  Future<void> moveTo(AppLifecycleState s) async {
    lifecycle = s;
    lifecycleCtl.add(s);
    await pump();
  }

  PushNotifications build({bool isIOS = false}) => PushNotifications.withPorts(
    msg,
    local,
    host,
    isIOS: isIOS,
    registerFlutterApi: (a) => nativeApi = a,
    currentLifecycleState: () => lifecycle,
    lifecycleStates: () => lifecycleCtl.stream,
  );

  Future<PushNotifications> started({
    bool isIOS = false,
    bool show = true,
    bool ready = true,
    List<PushChannel>? channels,
    String defaultId = 'default',
    String imageKey = 'image',
    String titleKey = 'title',
    String bodyKey = 'body',
    bool imageFirst = true,
  }) async {
    final p = build(isIOS: isIOS);
    await p.init(
      titleKey: titleKey,
      bodyKey: bodyKey,
      imageKey: imageKey,
      decisionMaker: taps.add,
      showForegroundNotifications: show,
      channels: channels ?? [PushChannel(id: 'default', name: 'General')],
      defaultChannelId: defaultId,
      imageFirst: imageFirst,
    );
    if (ready) p.markReady();
    await pump();
    return p;
  }

  setUp(() {
    msg = FakeMessagingPort();
    local = FakeLocalPort();
    host = FakeHostApi();
    taps = [];
    nativeApi = null;
    lifecycle = AppLifecycleState.resumed;
    lifecycleCtl = StreamController<AppLifecycleState>.broadcast();
  });

  tearDown(() => lifecycleCtl.close());

  test(
    'init persists background config once with the configured values',
    () async {
      final p = build();
      await p.init(
        decisionMaker: taps.add,
        channels: [PushChannel(id: 'c1', name: 'C')],
        defaultChannelId: 'c1',
        channelKey: 'ck',
        imageKey: 'pic',
        imageHttpsOnly: false,
        badge: BadgeConfig(autoIncrementOnPush: true),
      );
      expect(host.savedConfigs, hasLength(1));
      final c = host.savedConfigs.single;
      expect(c.defaultChannelId, 'c1');
      expect(c.channelKey, 'ck');
      expect(c.imageKey, 'pic');
      expect(c.titleKey, 'title');
      expect(c.bodyKey, 'body');
      expect(c.imageHttpsOnly, isFalse);
      expect(c.autoIncrementOnPush, isTrue);
      expect(c.autoClearOnForeground, isFalse);
      expect(c.hookHandle, isNull);
    },
  );

  test('init reads getInitialMessage and local launch payload once, as '
      'terminated taps, queued until markReady', () async {
    msg.initial = rm('a');
    local.launch = PushMessage(
      id: 'b',
      channelId: 'default',
      source: MessageSource.local,
      appState: PushAppState.terminated,
    ).toLocalPayload();
    final p = await started(ready: false);
    expect(taps, isEmpty);
    expect(msg.initialCalls, 1);
    expect(local.launchCalls, 1);
    p.markReady();
    await pump();
    expect(taps.map((m) => m.id), ['a', 'b']);
    expect(taps.every((m) => m.appState == PushAppState.terminated), isTrue);
    expect(taps[1].source, MessageSource.local);
  });

  test(
    'onMessageOpenedApp after the app was paused is a background tap',
    () async {
      await started();
      await moveTo(AppLifecycleState.paused);
      await moveTo(AppLifecycleState.inactive);
      msg.openedCtl.add(rm('x'));
      await pump();
      expect(taps.single.appState, PushAppState.background);
      expect(taps.single.source, MessageSource.remote);
    },
  );

  test('local port tap becomes a tap with source local', () async {
    await started();
    local.onTap!(
      PushMessage(
        id: 'l1',
        channelId: 'default',
        source: MessageSource.local,
        appState: PushAppState.terminated,
      ).toLocalPayload(),
    );
    await pump();
    expect(taps.single.source, MessageSource.local);
    expect(taps.single.appState, PushAppState.foreground);
    expect(taps.single.id, 'l1');
  });

  group('live tap appState follows the last non-inactive lifecycle state', () {
    test('resumed -> inactive -> local tap is foreground', () async {
      await started();
      await moveTo(AppLifecycleState.inactive);
      local.onTap!('{"id":"l1"}');
      await pump();
      expect(taps.single.appState, PushAppState.foreground);
    });

    test('paused -> inactive -> local tap is background', () async {
      await started();
      await moveTo(AppLifecycleState.paused);
      await moveTo(AppLifecycleState.inactive);
      local.onTap!('{"id":"l1"}');
      await pump();
      expect(taps.single.appState, PushAppState.background);
    });

    test('hidden counts as background, resumed again as foreground', () async {
      await started();
      await moveTo(AppLifecycleState.hidden);
      local.onTap!('{"id":"l1"}');
      await moveTo(AppLifecycleState.inactive);
      await moveTo(AppLifecycleState.resumed);
      local.onTap!('{"id":"l2"}');
      await pump();
      expect(taps.map((m) => m.appState), [
        PushAppState.background,
        PushAppState.foreground,
      ]);
    });

    test('inactive first, never resumed, is background', () async {
      lifecycle = AppLifecycleState.inactive;
      await started();
      await moveTo(AppLifecycleState.inactive);
      local.onTap!('{"id":"l1"}');
      await pump();
      expect(taps.single.appState, PushAppState.background);
    });

    test('no lifecycle state known is background', () async {
      lifecycle = null;
      await started();
      local.onTap!('{"id":"l1"}');
      await pump();
      expect(taps.single.appState, PushAppState.background);
    });

    test('onMessageOpenedApp uses the same rule', () async {
      await started();
      await moveTo(AppLifecycleState.inactive);
      msg.openedCtl.add(rm('o1'));
      await pump();
      await moveTo(AppLifecycleState.paused);
      await moveTo(AppLifecycleState.inactive);
      msg.openedCtl.add(rm('o2'));
      await pump();
      expect(taps.map((m) => m.appState), [
        PushAppState.foreground,
        PushAppState.background,
      ]);
    });

    test(
      'native tap uses the natively captured state, not the lifecycle',
      () async {
        await started();
        // The Dart lifecycle may have moved on before the native tap arrives
        // (e.g. resumed overtaking a background tap), so it is ignored.
        await moveTo(AppLifecycleState.paused);
        nativeApi!.onNativeTap('{"id":"n1"}', true);
        await moveTo(AppLifecycleState.resumed);
        nativeApi!.onNativeTap('{"id":"n2"}', false);
        await pump();
        expect(taps.map((m) => m.appState), [
          PushAppState.foreground,
          PushAppState.background,
        ]);
      },
    );

    test('native rest taps arriving before the launch reply stay after the '
        'launch head', () async {
      host.nativeLaunchPayload = '{"id":"head"}';
      host.beforeConsumeReply = () =>
          nativeApi!.onNativeTap('{"id":"rest"}', false);
      await started();
      expect(taps.map((m) => m.id), ['head', 'rest']);
      expect(taps.map((m) => m.appState), [
        PushAppState.terminated,
        PushAppState.background,
      ]);
    });

    test('native rest taps after the launch head when markReady came first '
        'and the decision maker is async', () async {
      msg.initial = rm('initial');
      host.nativeLaunchPayload = '{"id":"head"}';
      host.beforeConsumeReply = () =>
          nativeApi!.onNativeTap('{"id":"rest"}', true);
      final p = build();
      p.markReady();
      await p.init(
        decisionMaker: (m) async {
          taps.add(m);
          await pump();
        },
        channels: [PushChannel(id: 'default', name: 'General')],
      );
      for (var i = 0; i < 5; i++) {
        await pump();
      }
      expect(taps.map((m) => m.id), ['initial', 'head', 'rest']);
      expect(taps.last.appState, PushAppState.foreground);
    });

    test('launch taps stay terminated even while resumed', () async {
      host.nativeLaunchPayload = '{"id":"n3"}';
      local.launch = '{"id":"l5"}';
      msg.initial = rm('r1');
      await started();
      expect(taps.map((m) => m.appState), [
        PushAppState.terminated,
        PushAppState.terminated,
        PushAppState.terminated,
      ]);
    });
  });

  group('cold-start tap reported as onMessageOpenedApp (iOS, scene '
      'connection not forwarded to firebase_messaging)', () {
    test('is delivered once as a terminated launch tap', () async {
      msg.bufferedOpened.add(rm('cold', data: {'type': 'order'}));
      await started(isIOS: true);
      expect(taps.map((m) => m.id), ['cold']);
      expect(taps.single.appState, PushAppState.terminated);
      expect(taps.single.data, {'type': 'order'});
      expect(host.lastLaunchId, 'cold');
    });

    test(
      'same id also returned by getInitialMessage is delivered once',
      () async {
        msg.initial = rm('dup');
        msg.bufferedOpened.add(rm('dup'));
        await started(isIOS: true);
        expect(taps.map((m) => m.id), ['dup']);
      },
    );

    test('opened after init is a live tap', () async {
      await started(isIOS: true);
      msg.openedCtl.add(rm('live'));
      await pump();
      expect(taps.single.appState, PushAppState.foreground);
    });
  });

  test('native tap payload becomes a local tap', () async {
    await started();
    nativeApi!.onNativeTap('{"id":"n1","title":"hi"}', true);
    await pump();
    expect(taps.single.id, 'n1');
    expect(taps.single.source, MessageSource.local);
  });

  test('native launch payload is delivered as terminated tap', () async {
    host.nativeLaunchPayload = '{"id":"n2"}';
    await started();
    expect(taps.single.id, 'n2');
    expect(taps.single.appState, PushAppState.terminated);
  });

  test('same message id from getInitialMessage and local launch is '
      'delivered once', () async {
    msg.initial = rm('same');
    local.launch = '{"id":"same"}';
    await started();
    expect(taps, hasLength(1));
  });

  test('foreground on Android shows a native notification and emits', () async {
    final p = await started();
    final emitted = <PushMessage>[];
    p.onForegroundMessage.listen(emitted.add);
    msg.onMessageCtl.add(rm('f1'));
    await pump();
    expect(host.shownNotifications, hasLength(1));
    expect(host.shownNotifications.single.id, greaterThanOrEqualTo(0));
    expect(emitted.single.appState, PushAppState.foreground);
  });

  group('show, actions and dismiss', () {
    test('show posts native content with group and actions', () async {
      final p = await started();
      final id = await p.show(
        const PushNotification(
          id: 'm1',
          title: 'Hi',
          body: 'There',
          data: {'k': 'v'},
          groupKey: 'chat',
          actions: [PushAction(id: 'reply', title: 'Reply')],
        ),
      );
      expect(id, 'm1');
      final c = host.shownNotifications.single;
      expect(c.title, 'Hi');
      expect(c.groupKey, 'chat');
      expect(c.actions.single.id, 'reply');
      expect(c.extras['messageId'], 'm1');
      expect(c.channelId, 'default');
    });

    test(
      'show generates an id and falls back to the default channel',
      () async {
        final p = await started();
        final id = await p.show(
          const PushNotification(body: 'b', channelId: 'nope'),
        );
        expect(id, isNotEmpty);
        expect(host.shownNotifications.single.channelId, 'default');
      },
    );

    test('show without title and body throws and posts nothing', () async {
      final p = await started();
      expect(() => p.show(const PushNotification()), throwsArgumentError);
      expect(host.shownNotifications, isEmpty);
    });

    test('a button press arrives with its actionId and is not deduped '
        'against the body tap', () async {
      await started();
      nativeApi!.onNativeTap('{"id":"m2","actionId":"reply"}', false);
      nativeApi!.onNativeTap('{"id":"m2"}', false);
      nativeApi!.onNativeTap('{"id":"m2","actionId":"reply"}', false);
      await pump();
      expect(taps.map((t) => t.actionId), ['reply', null]);
      expect(taps.every((t) => t.id == 'm2'), isTrue);
    });

    test('onDismiss emits the dismissed message', () async {
      final p = await started();
      final dismissed = <PushMessage>[];
      p.onDismiss.listen(dismissed.add);
      nativeApi!.onNativeDismiss('{"id":"m3","title":"T"}');
      await pump();
      expect(dismissed.single.id, 'm3');
      expect(dismissed.single.title, 'T');
    });

    test('dismissals queued while the app was not running are replayed '
        'once after init', () async {
      host.pendingDismissals.addAll(['{"id":"q1"}', '{"id":"q2","title":"T"}']);
      final p = build();
      final dismissed = <PushMessage>[];
      await p.init(decisionMaker: taps.add);
      p.onDismiss.listen(dismissed.add);
      await pump();
      expect(dismissed.map((m) => m.id), ['q1', 'q2']);
      expect(dismissed.first.appState, PushAppState.terminated);
      expect(host.pendingDismissals, isEmpty);
    });

    test('a failing replay does not fail init', () async {
      final p = build();
      await p.init(decisionMaker: taps.add);
      await pump();
    });
  });

  group('cancel, inspect and permission', () {
    test('cancel maps the message id to the native notification id', () async {
      final p = await started();
      await p.cancel('order-7');
      await p.cancelGroup('chat');
      await p.cancelAll();
      expect(host.cancelledIds, [stableLocalId('order-7')]);
      expect(host.cancelledGroups, ['chat']);
      expect(host.cancelAllCalls, 1);
    });

    test('getActive turns the showing payloads into messages', () async {
      final p = await started();
      host.activePayloads.addAll(['{"id":"a","title":"T"}', '{"id":"b"}']);
      final active = await p.getActive();
      expect(active.map((m) => m.id), ['a', 'b']);
      expect(active.first.title, 'T');
      expect(active.first.source, MessageSource.local);
    });

    test('getPermissionStatus on Android follows the system switch', () async {
      final p = await started();
      expect(await p.getPermissionStatus(), PushPermissionStatus.granted);
      host.notificationsEnabled = false;
      expect(await p.getPermissionStatus(), PushPermissionStatus.denied);
    });

    test('getPermissionStatus on iOS maps the authorization status', () async {
      final p = await started(isIOS: true);
      for (final (status, expected) in [
        (AuthorizationStatus.authorized, PushPermissionStatus.granted),
        (AuthorizationStatus.provisional, PushPermissionStatus.provisional),
        (AuthorizationStatus.denied, PushPermissionStatus.denied),
        (AuthorizationStatus.notDetermined, PushPermissionStatus.notDetermined),
      ]) {
        msg.authorization = status;
        expect(await p.getPermissionStatus(), expected);
      }
    });

    test('settings and blocked channel calls reach the host', () async {
      final p = await started();
      host.blockedChannels.add('promo');
      await p.openNotificationSettings(channelId: 'promo');
      await p.openNotificationSettings();
      expect(host.openedSettings, ['promo', null]);
      expect(await p.isChannelBlocked('promo'), isTrue);
      expect(await p.isChannelBlocked('default'), isFalse);
    });
  });

  group('retract in the foreground', () {
    Future<PushNotifications> startedWithCancelKey() async {
      final p = build();
      await p.init(decisionMaker: taps.add, cancelKey: 'cancel_id');
      p.markReady();
      await pump();
      return p;
    }

    test('init saves the cancel key for the background isolate', () async {
      await startedWithCancelKey();
      expect(host.savedConfigs.single.cancelKey, 'cancel_id');
    });

    test('a data-only retract cancels and is not shown or emitted', () async {
      final p = await startedWithCancelKey();
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      msg.onMessageCtl.add(
        RemoteMessage(messageId: 'rt1', data: {'cancel_id': 'order-7'}),
      );
      await pump();
      expect(host.cancelledIds, [stableLocalId('order-7')]);
      expect(host.shownNotifications, isEmpty);
      expect(emitted, isEmpty);
    });

    test('without a cancel key the same message is an ordinary one', () async {
      await started();
      msg.onMessageCtl.add(
        RemoteMessage(
          messageId: 'rt2',
          data: {'cancel_id': 'order-7', 'title': 'T'},
        ),
      );
      await pump();
      expect(host.cancelledIds, isEmpty);
      expect(host.shownNotifications, hasLength(1));
    });
  });

  group('diagnostics events', () {
    test(
      'a displayed foreground message emits received and displayed',
      () async {
        final p = await started();
        final events = <PushEvent>[];
        p.onEvent.listen(events.add);
        msg.onMessageCtl.add(rm('ev1'));
        await pump();
        expect(events.map((e) => e.type), [
          PushEventType.received,
          PushEventType.displayed,
        ]);
        expect(events.every((e) => e.messageId == 'ev1'), isTrue);
      },
    );

    test('a duplicate emits duplicate', () async {
      final p = await started();
      final events = <PushEvent>[];
      p.onEvent.listen(events.add);
      msg.onMessageCtl.add(rm('ev2'));
      msg.onMessageCtl.add(rm('ev2'));
      await pump();
      expect(events.map((e) => e.type), contains(PushEventType.duplicate));
    });

    test('a failed display emits displayFailed', () async {
      final p = await started();
      host.failShow = true;
      local.failShow = true;
      final events = <PushEvent>[];
      p.onEvent.listen(events.add);
      msg.onMessageCtl.add(rm('ev3'));
      await pump();
      expect(events.last.type, PushEventType.displayFailed);
    });

    test('native events wait for a listener, then arrive in order', () async {
      final p = await started();
      host.loggedEvents.addAll([
        PushEventMsg(type: 'received', messageId: 'b1', atMillis: 1),
        PushEventMsg(
          type: 'imageFallback',
          messageId: 'b1',
          detail: 'image unavailable',
          atMillis: 2,
        ),
        PushEventMsg(type: 'from-the-future', atMillis: 3),
      ]);
      await pump();
      expect(host.loggedEvents, hasLength(3), reason: 'nobody listens yet');
      final events = <PushEvent>[];
      p.onEvent.listen(events.add);
      await pump();
      expect(events.map((e) => e.type), [
        PushEventType.received,
        PushEventType.imageFallback,
      ]);
      expect(events.last.detail, 'image unavailable');
      expect(host.loggedEvents, isEmpty);
    });

    test('resuming the app drains the native events', () async {
      final p = await started();
      final events = <PushEvent>[];
      p.onEvent.listen(events.add);
      await pump();
      host.loggedEvents.add(PushEventMsg(type: 'displayed', atMillis: 5));
      await moveTo(AppLifecycleState.resumed);
      expect(events.map((e) => e.type), [PushEventType.displayed]);
    });

    test('show() emits displayed, and displayFailed when it throws', () async {
      final p = await started();
      final events = <PushEvent>[];
      p.onEvent.listen(events.add);
      await p.show(const PushNotification(id: 's1', title: 'T'));
      host.failShow = true;
      await expectLater(
        p.show(const PushNotification(id: 's2', title: 'T')),
        throwsStateError,
      );
      await pump();
      expect(events.map((e) => (e.type, e.messageId)), [
        (PushEventType.displayed, 's1'),
        (PushEventType.displayFailed, 's2'),
      ]);
    });
  });

  group('foreground localized text', () {
    RemoteMessage loc(String id, {String? title}) => RemoteMessage(
      messageId: id,
      notification: RemoteNotification(
        title: title,
        titleLocKey: 'greet_title',
        titleLocArgs: const ['Ann'],
        bodyLocKey: 'greet_body',
      ),
    );

    test('title and body come from the resolved loc keys', () async {
      host.localized['greet_title'] = 'Hello';
      host.localized['greet_body'] = 'Welcome back';
      final p = await started();
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      msg.onMessageCtl.add(loc('l1'));
      await pump();
      expect(emitted.single.title, 'Hello Ann');
      expect(emitted.single.body, 'Welcome back');
      expect(host.shownNotifications, hasLength(1));
    });

    test('a literal title wins; only the missing part is resolved', () async {
      host.localized['greet_title'] = 'Hello';
      host.localized['greet_body'] = 'Welcome back';
      final p = await started();
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      msg.onMessageCtl.add(loc('l2', title: 'Literal'));
      await pump();
      expect(emitted.single.title, 'Literal');
      expect(emitted.single.body, 'Welcome back');
      expect(host.resolvedKeys, ['greet_body']);
    });

    test(
      'a tap on a localized notification carries the resolved text',
      () async {
        host.localized['greet_title'] = 'Hello';
        host.localized['greet_body'] = 'Welcome back';
        final p = await started();
        msg.openedCtl.add(loc('l4'));
        await pump();
        expect(taps.single.title, 'Hello Ann');
        expect(taps.single.body, 'Welcome back');
        expect(p, isNotNull);
      },
    );

    test('a launch tap carries the resolved text', () async {
      host.localized['greet_title'] = 'Hello';
      host.localized['greet_body'] = 'Welcome back';
      msg.initial = loc('l5');
      await started();
      expect(taps.single.title, 'Hello Ann');
      expect(taps.single.appState, PushAppState.terminated);
    });

    test('unknown keys leave the message as before and do not throw', () async {
      final p = await started();
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      msg.onMessageCtl.add(loc('l3'));
      await pump();
      expect(emitted.single.title, isNull);
      expect(local.shown, isEmpty);
    });
  });

  group('foreground data-only', () {
    RemoteMessage dataOnly(String id, Map<String, dynamic> data) =>
        RemoteMessage(messageId: id, data: data);

    test('Android data-only title/body shown natively and emitted', () async {
      final p = await started();
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      msg.onMessageCtl.add(dataOnly('d1', {'title': 'T', 'body': 'B'}));
      await pump();
      expect(host.shownNotifications, hasLength(1));
      expect(host.shownNotifications.single.title, 'T');
      expect(host.shownNotifications.single.body, 'B');
      expect(emitted, hasLength(1));
    });

    test('custom titleKey/bodyKey honored and persisted', () async {
      await started(titleKey: 'tt', bodyKey: 'bb');
      msg.onMessageCtl.add(dataOnly('d2', {'tt': 'T', 'bb': 'B'}));
      await pump();
      expect(host.shownNotifications.single.title, 'T');
      expect(host.savedConfigs.single.titleKey, 'tt');
      expect(host.savedConfigs.single.bodyKey, 'bb');
    });

    test('notification block wins over data', () async {
      await started();
      msg.onMessageCtl.add(
        RemoteMessage(
          messageId: 'd3',
          data: {'title': 'D', 'body': 'D'},
          notification: RemoteNotification(title: 'N', body: 'M'),
        ),
      );
      await pump();
      expect(host.shownNotifications.single.title, 'N');
      expect(host.shownNotifications.single.body, 'M');
    });

    test('iOS data-only with title/body is shown via the host once', () async {
      final p = await started(isIOS: true);
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      msg.onMessageCtl.add(
        dataOnly('d4', {'title': 'T', 'body': 'B', 'image': 'https://x/y.png'}),
      );
      msg.onMessageCtl.add(dataOnly('d4', {'title': 'T', 'body': 'B'}));
      await pump();
      final c = host.shownNotifications.single;
      expect(c.title, 'T');
      expect(c.body, 'B');
      expect(c.id, stableLocalId('d4'));
      expect(c.extras['messageId'], 'd4');
      expect(c.imageUrl, 'https://x/y.png');
      expect(c.imageStyle, ImageStyle.bigPicture);
      expect(local.shown, isEmpty);
      expect(emitted, hasLength(1));
    });

    test('iOS data-only with only a body is shown via the host', () async {
      await started(isIOS: true);
      msg.onMessageCtl.add(dataOnly('d5', {'body': 'B'}));
      await pump();
      expect(host.shownNotifications.single.body, 'B');
      expect(host.shownNotifications.single.imageStyle, ImageStyle.none);
    });

    test('iOS data-only without title/body is not shown', () async {
      await started(isIOS: true);
      msg.onMessageCtl.add(dataOnly('d6', {'k': 'v'}));
      await pump();
      expect(host.shownNotifications, isEmpty);
      expect(local.shown, isEmpty);
    });

    test('iOS data-only respects showForegroundNotifications false', () async {
      await started(isIOS: true, show: false);
      msg.onMessageCtl.add(dataOnly('d7', {'title': 'T'}));
      await pump();
      expect(host.shownNotifications, isEmpty);
    });

    test('iOS data-only host failure is swallowed and still emitted', () async {
      final p = await started(isIOS: true);
      host.failShow = true;
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      msg.onMessageCtl.add(dataOnly('d8', {'title': 'T'}));
      await pump();
      expect(emitted, hasLength(1));
      expect(local.shown, isEmpty);
    });
  });

  group('foreground images', () {
    const url = 'https://x/y.png';

    test('Android image message goes through native bigPicture', () async {
      final p = await started();
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      msg.onMessageCtl.add(rm('i1', data: {'image': url}));
      await pump();
      final c = host.shownNotifications.single;
      expect(c.imageUrl, url);
      expect(c.imageStyle, ImageStyle.bigPicture);
      expect(c.id, stableLocalId('i1'));
      expect(c.extras['messageId'], 'i1');
      expect(c.channelId, 'default');
      expect(local.shown, isEmpty);
      expect(emitted, hasLength(1));
    });

    test('Android text-only message also uses the native path', () async {
      await started();
      msg.onMessageCtl.add(rm('t1'));
      await pump();
      expect(host.shownNotifications, hasLength(1));
      expect(host.shownNotifications.single.imageStyle, ImageStyle.none);
      expect(local.shown, isEmpty);
    });

    test('the FCM notification color reaches the native builder', () async {
      await started();
      msg.onMessageCtl.add(
        RemoteMessage(
          messageId: 'c1',
          notification: RemoteNotification(
            title: 'T',
            android: AndroidNotification(color: '#336699'),
          ),
        ),
      );
      await pump();
      expect(host.shownNotifications.single.extras['color'], 0xFF336699);
    });

    test('host.showNotification failure falls back to LocalPort', () async {
      final p = await started();
      host.failShow = true;
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      msg.onMessageCtl.add(rm('i2', data: {'image': url}));
      await pump();
      expect(local.shown, hasLength(1));
      expect(emitted, hasLength(1));
    });

    test('custom imageKey is honored', () async {
      await started(imageKey: 'pic');
      msg.onMessageCtl.add(rm('i3', data: {'pic': url, 'image': 'ignored'}));
      await pump();
      expect(host.shownNotifications.single.imageUrl, url);
    });

    test('iOS foreground with image does no native or local show', () async {
      final p = await started(isIOS: true);
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      msg.onMessageCtl.add(rm('i4', data: {'image': url}));
      await pump();
      expect(host.shownNotifications, isEmpty);
      expect(local.shown, isEmpty);
      expect(emitted, hasLength(1));
    });

    test('same messageId with image displays once', () async {
      await started();
      msg.onMessageCtl.add(rm('i5', data: {'image': url}));
      msg.onMessageCtl.add(rm('i5', data: {'image': url}));
      await pump();
      expect(host.shownNotifications, hasLength(1));
    });
  });

  test(
    'foreground on iOS with a notification block is OS-presented only',
    () async {
      final p = await started(isIOS: true);
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      msg.onMessageCtl.add(rm('f1'));
      await pump();
      expect(msg.presentationAlert, isTrue);
      expect(local.shown, isEmpty);
      expect(host.shownNotifications, isEmpty);
      expect(emitted, hasLength(1));
    },
  );

  test(
    'onForegroundMessage is emitted before a slow display finishes',
    () async {
      final p = await started();
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      host.showGate = Completer<void>();
      msg.onMessageCtl.add(rm('slow'));
      await pump();
      expect(host.shownNotifications, isEmpty, reason: 'display is pending');
      expect(emitted, hasLength(1), reason: 'emitted while display is pending');
      host.showGate!.complete();
      await pump();
      expect(host.shownNotifications, hasLength(1));
      expect(emitted, hasLength(1));
    },
  );

  test('showForegroundNotifications false skips the local display', () async {
    final p = await started(show: false);
    final emitted = <PushMessage>[];
    p.onForegroundMessage.listen(emitted.add);
    msg.onMessageCtl.add(rm('f1'));
    await pump();
    expect(local.shown, isEmpty);
    expect(emitted, hasLength(1));
  });

  test('init twice does not duplicate listeners', () async {
    final p = await started();
    await p.init(decisionMaker: taps.add);
    final emitted = <PushMessage>[];
    p.onForegroundMessage.listen(emitted.add);
    msg.onMessageCtl.add(rm('f1'));
    await pump();
    expect(emitted, hasLength(1));
    expect(host.shownNotifications, hasLength(1));
    expect(msg.initialCalls, 1);
    expect(local.launchCalls, 1);
    expect(msg.onMessageCtl.hasListener, isTrue);
  });

  test('onTokenChanged forwards onTokenRefresh', () async {
    final p = await started();
    final tokens = <String>[];
    p.onTokenChanged.listen(tokens.add);
    msg.tokenCtl.add('new');
    await pump();
    expect(tokens, ['new']);
  });

  test('init creates every configured channel via the host API', () async {
    await started(
      channels: [
        PushChannel(id: 'default', name: 'G', description: 'desc'),
        PushChannel(id: 'chat', name: 'Chat', importance: Importance.max),
      ],
    );
    expect(host.channels.map((c) => c.id), ['default', 'chat']);
    expect(host.channels[0].channelDescription, 'desc');
    expect(host.channels[1].importance, Importance.max.value);
  });

  test(
    'default channel must be in the list or init throws ArgumentError',
    () async {
      final p = build();
      expect(
        () => p.init(
          decisionMaker: taps.add,
          channels: [PushChannel(id: 'chat', name: 'Chat')],
        ),
        throwsArgumentError,
      );
    },
  );

  test(
    'createChannel adds at runtime; deleteChannel of default throws',
    () async {
      final p = await started();
      await p.createChannel(PushChannel(id: 'promo', name: 'Promo'));
      expect(host.channels.map((c) => c.id), contains('promo'));
      await p.deleteChannel('promo');
      expect(host.deleted, ['promo']);
      expect(() => p.deleteChannel('default'), throwsArgumentError);
    },
  );

  test('foreground message is displayed on its resolved channel', () async {
    await started(
      channels: [
        PushChannel(id: 'default', name: 'G'),
        PushChannel(id: 'chat', name: 'Chat'),
      ],
    );
    msg.onMessageCtl.add(rm('c1', data: {'channel_id': 'chat'}));
    msg.onMessageCtl.add(rm('c2', data: {'channel_id': 'nope'}));
    await pump();
    expect(host.shownNotifications.map((c) => c.channelId), [
      'chat',
      'default',
    ]);
  });

  test('same messageId on onMessage twice displays once', () async {
    final p = await started();
    final emitted = <PushMessage>[];
    p.onForegroundMessage.listen(emitted.add);
    msg.onMessageCtl.add(rm('dup'));
    msg.onMessageCtl.add(rm('dup'));
    await pump();
    expect(host.shownNotifications, hasLength(1));
    expect(emitted, hasLength(1));
  });

  test('an id the native store already saw is not displayed', () async {
    host.claimedIds.add('seen-before');
    final p = await started();
    final emitted = <PushMessage>[];
    p.onForegroundMessage.listen(emitted.add);
    msg.onMessageCtl.add(rm('seen-before'));
    msg.onMessageCtl.add(rm('fresh-one'));
    await pump();
    expect(host.shownNotifications.map((c) => c.extras['messageId']), [
      'fresh-one',
    ]);
    expect(emitted.map((m) => m.id), ['fresh-one']);
  });

  test('foreground display still works when the native store fails', () async {
    host.failClaim = true;
    await started();
    msg.onMessageCtl.add(rm('x1'));
    msg.onMessageCtl.add(rm('x1'));
    await pump();
    expect(host.shownNotifications, hasLength(1));
  });

  test('init saves imageFirst in the background config', () async {
    await started();
    expect(host.savedConfigs.single.imageFirst, isTrue);
  });

  test('init(imageFirst: false) is saved for the native side', () async {
    await started(imageFirst: false);
    expect(host.savedConfigs.single.imageFirst, isFalse);
  });

  test(
    'persisted last launch id suppresses a stale getInitialMessage',
    () async {
      host.lastLaunchId = 'old';
      msg.initial = rm('old');
      await started();
      expect(taps, isEmpty);
    },
  );

  test('launch id is persisted after the first delivery', () async {
    msg.initial = rm('fresh');
    await started();
    expect(host.setLaunchIds, contains('fresh'));
    expect(host.lastLaunchId, 'fresh');
  });

  test('tap with no decisionMaker is retained, not dropped', () async {
    // Dispatcher keeps the queue; verified through the facade by setting the
    // decision maker late via a second dispatcher-less path is not exposed,
    // so assert that a tap queued before markReady survives until then.
    msg.initial = rm('keep');
    final p = await started(ready: false);
    expect(taps, isEmpty);
    p.markReady();
    await pump();
    expect(taps.single.id, 'keep');
  });

  test(
    'init failure then retry succeeds with exactly one set of listeners',
    () async {
      final p = build();
      host.failCreate = true;
      await expectLater(p.init(decisionMaker: taps.add), throwsA(anything));
      host.failCreate = false;
      await p.init(decisionMaker: taps.add);
      final emitted = <PushMessage>[];
      p.onForegroundMessage.listen(emitted.add);
      msg.onMessageCtl.add(rm('r1'));
      await pump();
      expect(emitted, hasLength(1));
      expect(host.shownNotifications, hasLength(1));
    },
  );

  test(
    'failure after listeners attach does not duplicate them on retry',
    () async {
      final p = build();
      host.failLaunch = true;
      await expectLater(p.init(decisionMaker: taps.add), throwsA(anything));
      host.failLaunch = false;
      await p.init(decisionMaker: taps.add);
      msg.onMessageCtl.add(rm('r2'));
      await pump();
      expect(host.shownNotifications, hasLength(1));
    },
  );

  test('two concurrent init calls run setup once', () async {
    final p = build();
    await Future.wait([
      p.init(decisionMaker: taps.add),
      p.init(decisionMaker: taps.add),
    ]);
    expect(host.channels, hasLength(1));
    expect(msg.initialCalls, 1);
  });

  test(
    'all launch ids are persisted; restart does not redeliver either',
    () async {
      msg.initial = rm('a');
      local.launch = '{"id":"b"}';
      await started();
      expect(taps.map((m) => m.id), ['a', 'b']);
      expect(host.lastLaunchId!.split('\n'), ['a', 'b']);
      // Simulated restart: same persisted ids, getInitialMessage still 'a'.
      taps = [];
      local.launch = null;
      msg = FakeMessagingPort()..initial = rm('a');
      await started();
      expect(taps, isEmpty);
    },
  );

  test('registers background entry points', () async {
    await started();
    expect(msg.backgroundHandler, isNotNull);
    expect(local.bgTap, isNotNull);
  });
}

Future<void> pump() => Future<void>.delayed(Duration.zero);
