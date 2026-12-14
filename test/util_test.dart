import 'package:flutter_test/flutter_test.dart';
import 'package:slide_sdk/slide_sdk.dart';

void main() {
  test('room code format matches the web app', () {
    expect(RegExp(r'^[a-z2-9]{3}-[a-z2-9]{4}-[a-z2-9]{3}$').hasMatch(SlideClient.newRoomCode()), isTrue);
  });

  test('room code validation', () {
    expect(SlideClient.isValidRoomCode('weekly-sync'), isTrue);
    expect(SlideClient.isValidRoomCode('  Weekly-Sync '), isTrue);
    expect(SlideClient.isValidRoomCode('x'), isFalse);
    expect(SlideClient.isValidRoomCode('bad room!'), isFalse);
  });

  test('invite link', () {
    expect(SlideClient.inviteLinkFor('Abc-Def', 'https://slide.com.ng/'), 'https://slide.com.ng/meet/abc-def');
  });

  test('join validates before touching the network', () async {
    expect(() => SlideClient().join(room: 'x', name: 'Ada'), throwsA(isA<SlideException>().having((e) => e.code, 'code', 'invalid-room')));
    expect(() => SlideClient().join(room: 'abc-def', name: ' '), throwsA(isA<SlideException>().having((e) => e.code, 'code', 'invalid-name')));
  });
}
