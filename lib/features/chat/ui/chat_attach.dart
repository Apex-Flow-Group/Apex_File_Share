import 'package:file_picker/file_picker.dart';

/// Picks files for the message box; they go with the next send. Empty when
/// nothing was picked. One without a path fails the send, as a file that is
/// gone does: left out, the user would read that everything was sent.
Future<List<String>> pickFilePaths() async {
  final picked = await FilePicker.platform.pickFiles(allowMultiple: true);
  return [for (final f in picked?.files ?? const <PlatformFile>[]) f.path ?? f.name];
}
