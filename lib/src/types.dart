import 'dart:typed_data';

import 'package:webrtc_interface/webrtc_interface.dart';

/// Which of a participant's three media slots a track belongs to.
enum TrackKind { audio, camera, screen }

/// State of the connection to one other participant.
enum SlideConnectionState { initial, connecting, connected, disconnected, failed, closed }

/// Someone in the room. The SDK updates these objects in place: treat the fields as read-only.
class Participant {
  Participant(this.id, this.name, {this.muted = false, this.hand = false, this.cam = false, this.sharing = false});

  final String id;
  final String name;
  bool muted;
  bool hand;

  /// Their camera is on.
  bool cam;

  /// They are sharing their screen.
  bool sharing;

  @override
  String toString() => 'Participant($name, $id)';
}

class ChatMessage {
  const ChatMessage({required this.id, required this.name, required this.text, required this.ts, required this.mine});

  final String id;
  final String name;
  final String text;
  final DateTime ts;

  /// True for messages you sent (the server echoes them back).
  final bool mine;
}

class ReceivedFile {
  const ReceivedFile({required this.from, required this.name, required this.size, required this.type, required this.data});

  final Participant from;
  final String name;
  final int size;
  final String type;
  final Uint8List data;
}

class SlideFileProgress {
  const SlideFileProgress(this.from, this.name, this.percent);
  final Participant from;
  final String name;
  final int percent;
}

/// Outcome of a meeting ending. For the host it arrives after the AI notes were written and emailed.
class MeetingEnd {
  const MeetingEnd({required this.ok, required this.notesSent, required this.to, required this.reason, required this.guest, required this.message});

  final bool ok;
  final bool notesSent;

  /// Address the AI notes were emailed to, if any.
  final String to;
  final String reason;

  /// True when you were a guest and the host ended the meeting.
  final bool guest;

  /// A human readable one-liner.
  final String message;
}

/// A remote microphone, camera or screen arrived. Attach [stream] to an `RTCVideoRenderer`.
class SlideRemoteTrack {
  const SlideRemoteTrack({required this.participant, required this.kind, required this.track, required this.stream});
  final Participant participant;
  final TrackKind kind;
  final MediaStreamTrack track;
  final MediaStream stream;
}

/// Your own microphone, camera or screen changed. [track] is null when stopped.
class SlideLocalTrack {
  const SlideLocalTrack({required this.kind, required this.track, this.stream});
  final TrackKind kind;
  final MediaStreamTrack? track;

  /// The stream to show in a local preview (set when the SDK opened the camera or screen itself).
  final MediaStream? stream;
}

class SlidePeerState {
  const SlidePeerState(this.participant, this.state);
  final Participant participant;
  final SlideConnectionState state;
}

class JoinResult {
  const JoinResult({required this.id, required this.hostId, required this.isHost, required this.peers, required this.inviteLink});
  final String id;
  final String? hostId;
  final bool isHost;

  /// People already in the room when you joined.
  final List<Participant> peers;
  final String inviteLink;
}

/// Error raised by the SDK. [message] is friendly enough to show; [code] is stable.
///
/// Codes: `invalid-room`, `invalid-name`, `mic-error`, `unreachable`, `rejected`, `timeout`, `reused`, `not-joined`,
/// `camera-error`, `screen-error`, `file-size`, `not-host`.
class SlideException implements Exception {
  const SlideException(this.message, [this.code = 'slide-error']);
  final String message;
  final String code;

  @override
  String toString() => 'SlideException($code): $message';
}
