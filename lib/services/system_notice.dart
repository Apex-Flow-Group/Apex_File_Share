/// What the user may turn off apart from the rest in the phone's settings.
enum NoticeKind { requests, messages, transfers }

/// [open] is a press on the notice itself.
enum NoticePress { open, accept, reject, stop }

/// One notice in the system's own shade.
class SystemNotice {
  const SystemNotice({
    required this.id,
    required this.kind,
    required this.title,
    required this.body,
    this.onOpen,
    this.accept,
    this.reject,
    this.onAnswer,
    this.timeout,
    this.failed = false,
  });

  /// A newer notice with the same id takes the place of the older one.
  final String id;
  final NoticeKind kind;
  final String title;
  final String body;

  /// Runs after the app is in front.
  final void Function()? onOpen;

  /// The buttons' words; no button without them.
  final String? accept;
  final String? reject;
  final void Function(bool accepted)? onAnswer;

  /// When it goes by itself.
  final Duration? timeout;

  /// Something went wrong: the app's own card says it as an error.
  final bool failed;
}
