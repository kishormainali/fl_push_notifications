import 'messages.g.dart';

/// What a [PushEvent] reports.
enum PushEventType {
  /// A push message reached the app (not a duplicate).
  received,

  /// The plugin posted a notification for it.
  displayed,

  /// The message id was seen before; nothing was shown or counted.
  duplicate,

  /// A retract message removed a notification (`init(cancelKey:)`).
  retracted,

  /// The image could not be fetched or posted; the text notification was
  /// shown without it.
  imageFallback,

  /// The plugin could not post the notification.
  displayFailed,
}

/// A delivery diagnostic, for analytics or logging. See
/// `PushNotifications.onEvent`.
class PushEvent {
  /// Creates an event.
  const PushEvent({
    required this.type,
    required this.time,
    this.messageId,
    this.detail,
  });

  /// What happened.
  final PushEventType type;

  /// The message id it concerns, when known.
  final String? messageId;

  /// A short reason or extra, such as why an image fell back.
  final String? detail;

  /// When it happened.
  final DateTime time;

  @override
  String toString() => 'PushEvent($type, $messageId, $detail)';
}

/// The wire form of [type].
PushEventMsg toEventMsg(
  PushEventType type, {
  String? messageId,
  String? detail,
  DateTime? at,
}) => PushEventMsg(
  type: type.name,
  messageId: messageId,
  detail: detail,
  atMillis: (at ?? DateTime.now()).millisecondsSinceEpoch,
);

/// The event of a logged [msg], or `null` for an unknown type.
PushEvent? eventFromMsg(PushEventMsg msg) {
  final type = PushEventType.values
      .where((t) => t.name == msg.type)
      .firstOrNull;
  if (type == null) return null;
  return PushEvent(
    type: type,
    messageId: msg.messageId,
    detail: msg.detail,
    time: DateTime.fromMillisecondsSinceEpoch(msg.atMillis),
  );
}
