import 'dart:math';
import 'dart:typed_data';

final RegExp roomPattern = RegExp(r'^[a-z0-9-]{3,40}$');
const int maxFileBytes = 25 * 1024 * 1024;
const int chunkBytes = 16384;

const String _slug = 'abcdefghjkmnpqrstuvwxyz23456789';

/// A fresh room code like `5bg-2bga-vsc` (same format as the web app's "New room").
String generateRoomCode() {
  final r = Random.secure();
  String part(int n) => List.generate(n, (_) => _slug[r.nextInt(_slug.length)]).join();
  return '${part(3)}-${part(4)}-${part(3)}';
}

String trimSlash(String s) => s.replaceAll(RegExp(r'/+$'), '');

Uint8List concatBytes(List<Uint8List> parts, int total) {
  final out = Uint8List(total);
  var off = 0;
  for (final p in parts) {
    out.setRange(off, off + p.length, p);
    off += p.length;
  }
  return out;
}

const Map<String, String> endReasons = {
  'no-organizer-email': 'Meeting ended. No organizer email was set, so nothing was sent',
  'smtp-not-configured': 'Meeting ended. The email server is not set up',
  'smtp-send-failed': 'Meeting ended, but the email could not be sent',
  'recipient-rejected': 'Meeting ended, but the email address was rejected',
};

/// Loosely typed JSON object from the socket -> Map<String, dynamic>.
Map<String, dynamic> asMap(Object? o) => o is Map ? Map<String, dynamic>.from(o) : <String, dynamic>{};
