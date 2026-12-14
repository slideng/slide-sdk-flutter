import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:socket_io_client/socket_io_client.dart' as sio;
import 'package:webrtc_interface/webrtc_interface.dart';

import 'flutter_webrtc_provider.dart';
import 'peer.dart';
import 'types.dart';
import 'util.dart';
import 'webrtc_provider.dart';

const String defaultSlideServer = 'https://slide.com.ng';

/// One seat in one Slide room. Works against the same server as the Slide web app, so Flutter, web, Android, Swing and
/// Node participants can share a room.
///
/// ```dart
/// final slide = SlideClient();
/// slide.onChat.listen((m) => print('${m.name}: ${m.text}'));
/// await slide.join(room: 'weekly-sync', name: 'Ada');
/// ```
///
/// A client is single-use: after [leave], [close] or the end of the meeting, create a new one.
class SlideClient {
  SlideClient({String server = defaultSlideServer, SlideWebRtc? webrtc})
      : server = trimSlash(server),
        _rtc = webrtc ?? const FlutterSlideWebRtc() {
    _bridge = _Bridge(this);
  }

  final String server;
  final SlideWebRtc _rtc;
  late final _Bridge _bridge;

  // ---- events (broadcast streams)
  final _joined = StreamController<Participant>.broadcast();
  final _left = StreamController<Participant>.broadcast();
  final _state = StreamController<Participant>.broadcast();
  final _host = StreamController<String>.broadcast();
  final _chat = StreamController<ChatMessage>.broadcast();
  final _track = StreamController<SlideRemoteTrack>.broadcast();
  final _local = StreamController<SlideLocalTrack>.broadcast();
  final _peer = StreamController<SlidePeerState>.broadcast();
  final _fileProgress = StreamController<SlideFileProgress>.broadcast();
  final _file = StreamController<ReceivedFile>.broadcast();
  final _forceMute = StreamController<String>.broadcast();
  final _shareDenied = StreamController<String>.broadcast();
  final _ending = StreamController<void>.broadcast();
  final _ended = StreamController<MeetingEnd>.broadcast();
  final _disconnected = StreamController<String>.broadcast();
  final _errors = StreamController<Object>.broadcast();

  Stream<Participant> get onParticipantJoined => _joined.stream;
  Stream<Participant> get onParticipantLeft => _left.stream;

  /// Mute, hand, camera or screen-share state of someone changed.
  Stream<Participant> get onParticipantState => _state.stream;

  /// Emits the new host's id.
  Stream<String> get onHostChanged => _host.stream;
  Stream<ChatMessage> get onChat => _chat.stream;

  /// A remote microphone, camera or screen arrived.
  Stream<SlideRemoteTrack> get onTrack => _track.stream;

  /// Your own camera, screen or microphone changed (use it for a local preview).
  Stream<SlideLocalTrack> get onLocalTrack => _local.stream;
  Stream<SlidePeerState> get onPeerState => _peer.stream;
  Stream<SlideFileProgress> get onFileProgress => _fileProgress.stream;
  Stream<ReceivedFile> get onFile => _file.stream;

  /// The host muted everyone. You are muted already; unmute when ready. Emits who did it.
  Stream<String> get onForceMute => _forceMute.stream;

  /// You tried to share while someone else was sharing. Emits their name.
  Stream<String> get onShareDenied => _shareDenied.stream;
  Stream<void> get onMeetingEnding => _ending.stream;

  /// The meeting is over. The client closes itself shortly after.
  Stream<MeetingEnd> get onMeetingEnded => _ended.stream;
  Stream<String> get onDisconnected => _disconnected.stream;

  /// Non-fatal problems.
  Stream<Object> get onError => _errors.stream;

  // ---- state
  sio.Socket? _socket;
  final Map<String, PeerLink> _peers = {};
  final Map<String, Participant> _people = {};
  Participant? _self;
  String _room = '';
  String? _hostId;
  bool _isJoined = false;
  bool _closed = false;
  bool _ended2 = false;
  final List<Completer<MeetingEnd>> _endWaiters = [];

  String _myId = '';
  Map<String, dynamic> _rtcConfig = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'}
    ],
    'sdpSemantics': 'unified-plan',
  };
  late MediaStream _localStream;
  MediaStreamTrack? _audioTrack;
  MediaStreamTrack? _camTrack;
  MediaStreamTrack? _screenTrack;

  MediaStream? _micStream, _camStream, _screenStream;
  bool _ownMic = false, _ownCam = false, _ownScreen = false;
  bool _muted = false, _hand = false;
  final Map<String, MediaStream> _streams = {};

  String get id => _myId;
  String get room => _room;
  String? get hostId => _hostId;
  bool get isHost => _myId.isNotEmpty && _myId == _hostId;
  Participant? get self => _self;

  /// Everyone else in the room.
  List<Participant> get participants => List.unmodifiable(_people.values);
  bool get isMuted => _muted;
  bool get isHandRaised => _hand;
  bool get isCameraOn => _camTrack != null;
  bool get isSharingScreen => _screenTrack != null;
  String get inviteLink => inviteLinkFor(_room, server);

  /// Latest remote stream of a participant (microphone, camera or screen), if one arrived.
  MediaStream? getStream(String participantId, TrackKind kind) => _streams['$participantId|${kind.name}'];

  /// A fresh room code like `5bg-2bga-vsc`.
  static String newRoomCode() => generateRoomCode();
  static bool isValidRoomCode(String code) => roomPattern.hasMatch(code.trim().toLowerCase());
  static String inviteLinkFor(String room, [String server = defaultSlideServer]) => '${trimSlash(server)}/meet/${room.trim().toLowerCase()}';

  // ------------------------------------------------------------ joining

  /// Joins (or creates) a room. [email] is optional: the room creator's address receives the AI notes when the meeting
  /// ends. Pass `audio: false` to join without a microphone (you start muted), or [micTrack] to use your own track.
  Future<JoinResult> join({
    required String room,
    required String name,
    String? email,
    bool audio = true,
    Map<String, dynamic>? audioConstraints,
    MediaStreamTrack? micTrack,
  }) async {
    if (_closed || _socket != null) throw const SlideException('This client was already used. Create a new SlideClient.', 'reused');
    final code = room.trim().toLowerCase();
    var nm = name.trim();
    if (nm.length > 24) nm = nm.substring(0, 24);
    if (nm.isEmpty) throw const SlideException('Enter a name so others know who you are.', 'invalid-name');
    if (!roomPattern.hasMatch(code)) throw const SlideException('Room codes use 3–40 letters, numbers or dashes.', 'invalid-room');
    _room = code;

    try {
      await _prepareMedia(audio, audioConstraints, micTrack);
      final socket = _socket = sio.io(
        server,
        sio.OptionBuilder().setTransports(['websocket']).disableAutoConnect().disableReconnection().enableForceNew().build(),
      );
      final connected = Completer<void>();
      socket.on('connect', (_) {
        if (!connected.isCompleted) connected.complete();
      });
      socket.on('connect_error', (e) {
        if (!connected.isCompleted) {
          connected.completeError(SlideException("Can't reach the Slide server ($e).", 'unreachable'));
        } else if (_isJoined && !_closed && !_ended2) {
          _disconnected.add('Connection problem.');
        }
      });
      socket.connect();
      await connected.future.timeout(const Duration(seconds: 15), onTimeout: () => throw const SlideException("Can't reach the Slide server.", 'unreachable'));
      _bind(socket);

      final ack = Completer<Map<String, dynamic>>();
      socket.emitWithAck(
        'join-room',
        {'roomId': code, 'name': nm, 'email': (email ?? '').trim()},
        ack: (dynamic r) {
          if (!ack.isCompleted) ack.complete(asMap(r));
        },
      );
      final res = await ack.future.timeout(const Duration(seconds: 15), onTimeout: () => throw const SlideException('The Slide server did not answer.', 'timeout'));
      if (res['error'] != null) throw SlideException(res['error'].toString(), 'rejected');

      _myId = res['id'] as String;
      _hostId = res['host'] as String?;
      final ice = res['iceServers'];
      if (ice is List && ice.isNotEmpty) {
        _rtcConfig = {'iceServers': ice.map((e) => asMap(e)).toList(), 'sdpSemantics': 'unified-plan'};
      }
      _self = Participant(_myId, nm, muted: _muted);
      _isJoined = true;

      final peers = <Participant>[];
      for (final raw in (res['peers'] as List? ?? const [])) {
        final p = asMap(raw);
        final part = Participant(p['id'] as String, (p['name'] as String?) ?? 'Guest',
            muted: p['muted'] == true, hand: p['hand'] == true, cam: p['cam'] == true, sharing: p['sharing'] == true);
        _people[part.id] = part;
        peers.add(part);
        _link(part.id, initiator: true); // the newcomer makes the first offer
      }
      if (_audioTrack != null) _local.add(SlideLocalTrack(kind: TrackKind.audio, track: _audioTrack, stream: _micStream));
      if (_muted) _pushState();
      return JoinResult(id: _myId, hostId: _hostId, isHost: isHost, peers: peers, inviteLink: inviteLink);
    } catch (e) {
      await close();
      rethrow;
    }
  }

  Future<void> _prepareMedia(bool audio, Map<String, dynamic>? constraints, MediaStreamTrack? micTrack) async {
    _localStream = await _rtc.createLocalMediaStream('slide-local');
    if (micTrack != null) {
      _audioTrack = micTrack;
      return;
    }
    if (audio) {
      try {
        final s = await _rtc.getUserMedia({
          'audio': constraints ?? {'echoCancellation': true, 'noiseSuppression': true, 'autoGainControl': true},
          'video': false,
        });
        _micStream = s;
        _ownMic = true;
        _audioTrack = s.getAudioTracks().first;
        return;
      } catch (e) {
        throw const SlideException('Could not start your microphone. Allow microphone access, or join with audio: false.', 'mic-error');
      }
    }
    _muted = true; // joined without a microphone
  }

  void _link(String peerId, {required bool initiator}) {
    _peers.remove(peerId)?.close();
    _peers[peerId] = PeerLink(_bridge, peerId, initiator: initiator);
  }

  // ------------------------------------------------------------ controls

  void setMuted(bool muted) {
    _muted = muted;
    final t = _audioTrack;
    if (t != null) t.enabled = !muted;
    _pushState();
  }

  void setHandRaised(bool raised) {
    _hand = raised;
    _pushState();
  }

  void sendChat(String text) {
    final t = text.trim();
    if (_socket == null || !_isJoined || t.isEmpty) return;
    _socket!.emit('chat', t);
  }

  /// Host only: mutes everyone else (they can unmute themselves).
  void muteAll() {
    if (isHost) _socket?.emit('host-mute-all');
  }

  /// Turns the camera on. Pass [constraints] to override the default (front camera, 640x480).
  Future<void> startCamera({Map<String, dynamic>? constraints}) async {
    _requireJoined();
    try {
      final s = await _rtc.getUserMedia({
        'audio': false,
        'video': constraints ??
            {
              'facingMode': 'user',
              'mandatory': {'minWidth': '640', 'minHeight': '480', 'minFrameRate': '24'},
              'optional': [],
            },
      });
      await _applyLocal(TrackKind.camera, s.getVideoTracks().first, s, owned: true);
    } catch (e) {
      throw const SlideException('Could not start the camera. Check the camera permission.', 'camera-error');
    }
  }

  Future<void> stopCamera() => _applyLocal(TrackKind.camera, null, null, owned: false);

  /// Shares the screen. Only one person can share at a time. On Android a foreground service is required first (see README).
  Future<void> startScreenShare() async {
    _requireJoined();
    for (final p in _people.values) {
      if (p.sharing) {
        _shareDenied.add(p.name);
        return;
      }
    }
    try {
      final s = await _rtc.getDisplayMedia({'video': true, 'audio': false});
      await _applyLocal(TrackKind.screen, s.getVideoTracks().first, s, owned: true);
    } catch (e) {
      throw const SlideException('Could not share the screen.', 'screen-error');
    }
  }

  Future<void> stopScreenShare() => _applyLocal(TrackKind.screen, null, null, owned: false);

  /// Use your own camera or screen track instead of `startCamera()` / `startScreenShare()`. Pass null to stop.
  Future<void> setCameraTrack(MediaStreamTrack? track) => _applyLocal(TrackKind.camera, track, null, owned: false);
  Future<void> setScreenTrack(MediaStreamTrack? track) => _applyLocal(TrackKind.screen, track, null, owned: false);

  void _requireJoined() {
    if (!_isJoined) throw const SlideException('Join a room first.', 'not-joined');
  }

  Future<void> _applyLocal(TrackKind kind, MediaStreamTrack? track, MediaStream? stream, {required bool owned}) async {
    _requireJoined();
    final isCam = kind == TrackKind.camera;
    final old = isCam ? _camTrack : _screenTrack;
    final oldOwned = isCam ? _ownCam : _ownScreen;
    final oldStream = isCam ? _camStream : _screenStream;
    if (old != null && old != track) {
      old.onEnded = null;
      if (oldOwned) {
        try {
          await old.stop();
          await oldStream?.dispose();
        } catch (_) {}
      }
    }
    if (isCam) {
      _camTrack = track;
      _ownCam = owned;
      _camStream = stream;
    } else {
      _screenTrack = track;
      _ownScreen = owned;
      _screenStream = stream;
    }
    track?.onEnded = () => _applyLocal(kind, null, null, owned: false); // e.g. the user stopped sharing from the system UI
    for (final p in _peers.values) {
      await p.refreshTracks();
    }
    _local.add(SlideLocalTrack(kind: kind, track: track, stream: stream));
    _pushState();
  }

  /// Host only: ends the meeting for everyone. Resolves for the host once the AI notes were written and emailed
  /// (can take a while). Guests receive [onMeetingEnding] and [onMeetingEnded].
  Future<MeetingEnd> endMeeting() {
    if (!_isJoined || !isHost || _socket == null) return Future.error(const SlideException('Only the host can end the meeting.', 'not-host'));
    final c = Completer<MeetingEnd>();
    _endWaiters.add(c);
    for (final p in _peers.values) {
      p.sendText('{"t":"meeting-end"}'); // reaches guests even if the server is slow
    }
    _socket!.emitWithAck('end-meeting', null, ack: (dynamic r) {
      final why = asMap(r)['reason'];
      if ((why == 'not-host' || why == 'not-in-room') && !c.isCompleted) c.completeError(SlideException(why as String, why));
    });
    return c.future.timeout(const Duration(seconds: 60), onTimeout: () => _makeEnd({'ok': false, 'reason': 'timeout'}));
  }

  /// Leaves for yourself only. If you are the host, hosting passes to someone else.
  Future<void> leave() async {
    try {
      if (_socket != null && _isJoined) _socket!.emit('leave-room');
    } catch (_) {}
    await close();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final p in _peers.values) {
      await p.close();
    }
    _peers.clear();
    if (_ownCam) await _stopQuietly(_camTrack, _camStream);
    if (_ownScreen) await _stopQuietly(_screenTrack, _screenStream);
    if (_ownMic) await _stopQuietly(_audioTrack, _micStream);
    _camTrack = _screenTrack = null;
    try {
      _socket?.dispose();
    } catch (_) {}
    for (final c in [_joined, _left, _state, _host, _chat, _track, _local, _peer, _fileProgress, _file, _forceMute, _shareDenied, _ending, _ended, _disconnected, _errors]) {
      unawaited(c.close());
    }
  }

  Future<void> _stopQuietly(MediaStreamTrack? t, MediaStream? s) async {
    try {
      await t?.stop();
      await s?.dispose();
    } catch (_) {}
  }

  // ------------------------------------------------------------ files and AI notes

  /// Sends a file (max 25 MB) peer-to-peer to everyone connected. Resolves with how many people it went to.
  Future<int> sendFile(Uint8List data, {required String name, String type = 'application/octet-stream', void Function(int percent)? onProgress}) async {
    _requireJoined();
    if (data.isEmpty || data.length > maxFileBytes) throw const SlideException('Files must be between 1 byte and 25 MB.', 'file-size');
    final fn = name.replaceAll(RegExp(r'[\\/]'), '_');
    final safe = fn.length > 120 ? fn.substring(0, 120) : fn;
    _shareWithNotes(safe, type, data);
    final open = _peers.values.where((p) => p.isOpen).toList();
    if (open.isEmpty) return 0;
    final meta = jsonEncode({'t': 'meta', 'name': safe, 'size': data.length, 'type': type});
    for (final p in open) {
      await p.sendText(meta);
    }
    var sent = 0;
    for (var off = 0; off < data.length; off += chunkBytes) {
      final end = off + chunkBytes < data.length ? off + chunkBytes : data.length;
      final chunk = Uint8List.sublistView(data, off, end);
      for (final p in open) {
        await p.sendBytes(chunk);
      }
      sent = end;
      onProgress?.call((sent * 100) ~/ data.length);
    }
    for (final p in open) {
      await p.sendText('{"t":"end"}');
    }
    return open.length;
  }

  void _shareWithNotes(String name, String type, Uint8List data) { // text-like files also feed the AI notes
    if (_socket == null || data.length > 4 * 1024 * 1024) return;
    if (!RegExp(r'\.(txt|csv|pdf|docx|pptx)$', caseSensitive: false).hasMatch(name)) return;
    _socket!.emit('file-for-summary', {'name': name, 'type': type, 'data': base64Encode(data)});
  }

  /// Sends a roughly 10 second audio clip (WAV or WebM) for the AI notes. The SDK does not record audio by itself on Flutter:
  /// capture it with a recorder package of your choice and pass it here.
  void sendAudioClip(Uint8List data, {String mime = 'audio/wav'}) {
    if (_socket == null || !_isJoined || _ended2) return;
    _socket!.emit('audio-chunk', {'audio': base64Encode(data), 'mime': mime, 'ts': DateTime.now().millisecondsSinceEpoch});
  }

  // ------------------------------------------------------------ server events

  void _bind(sio.Socket s) {
    s.on('user-joined', (d) {
      final p = asMap(d);
      final part = Participant(p['id'] as String, (p['name'] as String?) ?? 'Guest');
      _people[part.id] = part;
      _link(part.id, initiator: false);
      _joined.add(part);
    });
    s.on('user-left', (d) {
      final pid = asMap(d)['id'] as String?;
      if (pid == null) return;
      _peers.remove(pid)?.close();
      for (final k in TrackKind.values) {
        _streams.remove('$pid|${k.name}');
      }
      final part = _people.remove(pid);
      if (part != null) _left.add(part);
    });
    s.on('peer-state', (d) {
      final st = asMap(d);
      final p = _people[st['id']];
      if (p == null) return;
      p.muted = st['muted'] == true;
      p.hand = st['hand'] == true;
      p.cam = st['cam'] == true;
      p.sharing = st['sharing'] == true;
      _state.add(p);
    });
    s.on('host-changed', (d) {
      _hostId = asMap(d)['id'] as String?;
      if (_hostId != null) _host.add(_hostId!);
    });
    s.on('offer', (d) {
      final m = asMap(d);
      final o = m['offer'];
      if (o is Map) _peers[m['sender']]?.handleOffer(asMap(o));
    });
    s.on('answer', (d) {
      final m = asMap(d);
      final a = m['answer'];
      if (a is Map) _peers[m['sender']]?.handleAnswer(asMap(a));
    });
    s.on('ice-candidate', (d) {
      final m = asMap(d);
      final c = m['candidate'];
      if (c is Map) _peers[m['sender']]?.handleCandidate(asMap(c));
    });
    s.on('chat', (d) {
      final m = asMap(d);
      _chat.add(ChatMessage(
        id: m['id'] as String? ?? '',
        name: m['name'] as String? ?? '',
        text: m['text'] as String? ?? '',
        ts: DateTime.fromMillisecondsSinceEpoch((m['ts'] as num?)?.toInt() ?? 0),
        mine: m['id'] == _myId,
      ));
    });
    s.on('force-mute', (d) {
      if (_muted) return;
      setMuted(true);
      _forceMute.add((asMap(d)['by'] as String?) ?? 'The host');
    });
    s.on('share-denied', (d) {
      if (_screenTrack != null) unawaited(stopScreenShare());
      _shareDenied.add((asMap(d)['by'] as String?) ?? 'Someone');
    });
    s.on('meeting-ending', (_) => _ending.add(null));
    s.on('meeting-ended', (d) => _finishEnding(_makeEnd(asMap(d))));
    s.on('disconnect', (reason) {
      if (_isJoined && !_closed && !_ended2) _disconnected.add('$reason');
    });
  }

  MeetingEnd _makeEnd(Map<String, dynamic> d) {
    final guest = d['guest'] == true;
    final sent = d['notesSent'] == true;
    final to = (d['to'] as String?) ?? '';
    final reason = (d['reason'] as String?) ?? '';
    final message = guest ? 'The host ended this meeting.' : sent ? 'Notes emailed to $to' : (endReasons[reason] ?? 'Meeting ended');
    return MeetingEnd(ok: d['ok'] == true, notesSent: sent, to: to, reason: reason, guest: guest, message: message);
  }

  void _finishEnding(MeetingEnd end) {
    if (_ended2) return;
    _ended2 = true;
    for (final w in _endWaiters) {
      if (!w.isCompleted) w.complete(end);
    }
    _endWaiters.clear();
    _ended.add(end);
    Timer(const Duration(milliseconds: 1500), () => unawaited(close()));
  }

  void _pushState() {
    final me = _self;
    if (me != null) {
      me.muted = _muted;
      me.hand = _hand;
      me.cam = _camTrack != null;
      me.sharing = _screenTrack != null;
    }
    if (_socket == null || !_isJoined || _closed) return;
    _socket!.emit('state', {'muted': _muted, 'hand': _hand, 'cam': _camTrack != null, 'sharing': _screenTrack != null});
  }
}

/// What [PeerLink] sees of the client. Kept separate so the client's public API stays small.
class _Bridge implements PeerHost {
  _Bridge(this.c);
  final SlideClient c;

  @override
  String get myId => c._myId;
  @override
  SlideWebRtc get rtc => c._rtc;
  @override
  Map<String, dynamic> get rtcConfig => c._rtcConfig;
  @override
  MediaStream get localStream => c._localStream;
  @override
  MediaStreamTrack? get audioTrack => c._audioTrack;
  @override
  MediaStreamTrack? get camTrack => c._camTrack;
  @override
  MediaStreamTrack? get screenTrack => c._screenTrack;

  @override
  void signal(String event, String target, Map<String, dynamic> payload) {
    if (c._socket != null && !c._closed) c._socket!.emit(event, {'target': target, ...payload});
  }

  @override
  void onRemoteTrack(String peerId, TrackKind kind, MediaStreamTrack track, MediaStream stream) {
    final p = c._people[peerId];
    if (p == null || c._closed) return;
    c._streams['$peerId|${kind.name}'] = stream;
    c._track.add(SlideRemoteTrack(participant: p, kind: kind, track: track, stream: stream));
  }

  @override
  void onConnectionState(String peerId, SlideConnectionState state) {
    final p = c._people[peerId];
    if (p != null && !c._closed) c._peer.add(SlidePeerState(p, state));
  }

  @override
  void onFileProgress(String peerId, String name, int percent) {
    final p = c._people[peerId];
    if (p != null && !c._closed) c._fileProgress.add(SlideFileProgress(p, name, percent));
  }

  @override
  void onFile(String peerId, String name, String type, Uint8List data) {
    final p = c._people[peerId];
    if (p != null && !c._closed) c._file.add(ReceivedFile(from: p, name: name, size: data.length, type: type, data: data));
  }

  @override
  void onPeerMeetingEnd(String peerId) { // only the host's word counts
    if (peerId == c._hostId) c._finishEnding(c._makeEnd({'ok': true, 'guest': true}));
  }

  @override
  void onProblem(Object error) {
    if (!c._closed) c._errors.add(error);
  }
}
