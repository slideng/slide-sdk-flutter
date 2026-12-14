import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:webrtc_interface/webrtc_interface.dart';

import 'types.dart';
import 'util.dart';
import 'webrtc_provider.dart';

/// What a [PeerLink] needs from the client that owns it.
abstract class PeerHost {
  String get myId;
  SlideWebRtc get rtc;
  Map<String, dynamic> get rtcConfig;
  MediaStream get localStream;
  MediaStreamTrack? get audioTrack;
  MediaStreamTrack? get camTrack;
  MediaStreamTrack? get screenTrack;
  void signal(String event, String target, Map<String, dynamic> payload);
  void onRemoteTrack(String peerId, TrackKind kind, MediaStreamTrack track, MediaStream stream);
  void onConnectionState(String peerId, SlideConnectionState state);
  void onFileProgress(String peerId, String name, int percent);
  void onFile(String peerId, String name, String type, Uint8List data);
  void onPeerMeetingEnd(String peerId);
  void onProblem(Object error);
}

class _Rx {
  _Rx(this.name, this.type, this.size);
  final String name;
  final String type;
  final int size;
  final List<Uint8List> parts = [];
  int got = 0;
  int last = -1;
}

/// One RTCPeerConnection to one participant, laid out like the Slide web app: a microphone slot, a camera slot, a screen
/// slot and a pre-negotiated data channel "files" (id 1). Uses "perfect negotiation": the newcomer offers first and
/// collisions are resolved by a polite/impolite rule. All work is serialised on one queue.
class PeerLink {
  PeerLink(this._host, this.id, {required bool initiator})
      : _polite = _host.myId.compareTo(id) > 0,
        _negotiated = initiator,
        _initiator = initiator {
    _chain = _init().catchError((Object e) => _host.onProblem(e));
  }

  final PeerHost _host;
  final String id;
  final bool _polite;
  final bool _initiator;
  bool _negotiated;

  late final RTCPeerConnection _pc;
  late final RTCDataChannel _dc;
  late Future<void> _chain;
  bool _ready = false;
  bool _closed = false;
  bool _making = false;
  bool _ignore = false;
  bool _remoteSet = false;
  bool _needAgain = false;
  int _videoSeen = 0;
  int _negSeq = 0; // counts "renegotiation needed" events
  int _covered = 0; // events up to this number are already covered by an offer we created
  SlideConnectionState _state = SlideConnectionState.initial;
  Timer? _retry;
  final List<RTCIceCandidate> _pending = [];
  _Rx? _rx;
  int _sent = 0;

  Future<void> _init() async {
    final pc = _pc = await _host.rtc.createPeerConnection(_host.rtcConfig);
    if (_closed) {
      await pc.close();
      return;
    }
    final init = RTCDataChannelInit()
      ..ordered = true
      ..negotiated = true
      ..id = 1
      ..binaryType = 'binary';
    _dc = await pc.createDataChannel('files', init);
    _dc.onMessage = _onChannelMessage;

    pc.onIceCandidate = (c) {
      if (c.candidate == null || c.candidate!.isEmpty) return;
      _host.signal('ice-candidate', id, {
        'candidate': {'candidate': c.candidate, 'sdpMid': c.sdpMid, 'sdpMLineIndex': c.sdpMLineIndex},
      });
    };
    pc.onTrack = (e) => _onTrack(e);
    pc.onConnectionState = (s) => _onState(_mapConnection(s));
    pc.onIceConnectionState = (s) => _onState(_mapIce(s));
    pc.onRenegotiationNeeded = () {
      final seq = ++_negSeq;
      if (!_negotiated) return; // the newcomer makes the first offer; the other side only answers
      _queue(() => _negotiate(seq));
    };

    // Slots. As the one who offers, we lay out the slots ourselves. As the one who answers, the slots come from the other
    // side's offer (a browser only reuses slots that were created with addTrack), so we only pre-add the microphone.
    final stream = _host.localStream;
    final mic = _host.audioTrack;
    if (mic != null) await pc.addTrack(mic, stream);
    if (_initiator) {
      if (mic == null) {
        await pc.addTransceiver(
            kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
            init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly));
      }
      for (var i = 0; i < 2; i++) {
        await pc.addTransceiver(
            kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
            init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendRecv, streams: [stream]));
      }
    }
    _ready = true;
    if (_closed) {
      // close() was called while we were still building the connection
      try {
        await _dc.close();
      } catch (_) {}
      await pc.close();
      return;
    }
    await _applyLocalTracks();
  }

  // ---- queue

  void _queue(Future<void> Function() fn) {
    _chain = _chain.then((_) async {
      if (_closed || !_ready) return;
      try {
        await fn();
      } catch (e) {
        if (!_closed) _host.onProblem(e);
      }
    });
  }

  // ---- negotiation

  Future<void> _negotiate(int seq) async {
    if (seq <= _covered) return; // an offer created after this event already includes the change
    final pc = _pc;
    if (await pc.getSignalingState() != RTCSignalingState.RTCSignalingStateStable) {
      _needAgain = true;
      return;
    }
    _needAgain = false;
    _covered = _negSeq;
    _making = true;
    try {
      final offer = await pc.createOffer();
      if (await pc.getSignalingState() != RTCSignalingState.RTCSignalingStateStable) return;
      await pc.setLocalDescription(offer);
      final ld = await pc.getLocalDescription() ?? offer;
      _host.signal('offer', id, {
        'offer': {'type': ld.type, 'sdp': ld.sdp},
      });
    } finally {
      _making = false;
    }
  }

  void handleOffer(Map<String, dynamic> offer) {
    _queue(() async {
      final pc = _pc;
      final st = await pc.getSignalingState();
      _ignore = !_polite && (_making || st != RTCSignalingState.RTCSignalingStateStable);
      if (_ignore) return;
      if (st == RTCSignalingState.RTCSignalingStateHaveLocalOffer) {
        try {
          await pc.setLocalDescription(RTCSessionDescription('', 'rollback'));
        } catch (_) {/* implicit rollback below */}
      }
      await pc.setRemoteDescription(RTCSessionDescription(offer['sdp'] as String?, offer['type'] as String?));
      _remoteSet = true;
      await _flush();
      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      _negotiated = true; // from now on this side may also start renegotiations
      final ld = await pc.getLocalDescription() ?? answer;
      _host.signal('answer', id, {
        'answer': {'type': ld.type, 'sdp': ld.sdp},
      });
      await _applyLocalTracks(); // the video slots exist now
      if (_needAgain) await _negotiate(_negSeq);
    });
  }

  void handleAnswer(Map<String, dynamic> answer) {
    _queue(() async {
      final pc = _pc;
      if (await pc.getSignalingState() != RTCSignalingState.RTCSignalingStateHaveLocalOffer) return;
      await pc.setRemoteDescription(RTCSessionDescription(answer['sdp'] as String?, answer['type'] as String?));
      _remoteSet = true;
      await _flush();
      await _applyLocalTracks();
      if (_needAgain) await _negotiate(_negSeq);
    });
  }

  void handleCandidate(Map<String, dynamic> c) {
    final cand = c['candidate'] as String?;
    if (cand == null || cand.isEmpty) return;
    final ice = RTCIceCandidate(cand, c['sdpMid'] as String?, (c['sdpMLineIndex'] as num?)?.toInt());
    _queue(() async {
      if (!_remoteSet) {
        _pending.add(ice);
        return;
      }
      try {
        await _pc.addCandidate(ice);
      } catch (e) {
        if (!_ignore) rethrow;
      }
    });
  }

  Future<void> _flush() async {
    while (_pending.isNotEmpty) {
      try {
        await _pc.addCandidate(_pending.removeAt(0));
      } catch (_) {/* stale candidate */}
    }
  }

  // ---- connection state

  SlideConnectionState _mapConnection(RTCPeerConnectionState s) {
    switch (s) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        return SlideConnectionState.connected;
      case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
        return SlideConnectionState.connecting;
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        return SlideConnectionState.disconnected;
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        return SlideConnectionState.failed;
      case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
        return SlideConnectionState.closed;
      case RTCPeerConnectionState.RTCPeerConnectionStateNew:
        return SlideConnectionState.initial;
    }
  }

  SlideConnectionState _mapIce(RTCIceConnectionState s) {
    switch (s) {
      case RTCIceConnectionState.RTCIceConnectionStateConnected:
      case RTCIceConnectionState.RTCIceConnectionStateCompleted:
        return SlideConnectionState.connected;
      case RTCIceConnectionState.RTCIceConnectionStateChecking:
        return SlideConnectionState.connecting;
      case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
        return SlideConnectionState.disconnected;
      case RTCIceConnectionState.RTCIceConnectionStateFailed:
        return SlideConnectionState.failed;
      case RTCIceConnectionState.RTCIceConnectionStateClosed:
        return SlideConnectionState.closed;
      default:
        return _state;
    }
  }

  void _onState(SlideConnectionState s) {
    if (s == _state || _closed) return;
    _state = s;
    _retry?.cancel();
    _host.onConnectionState(id, s);
    // Either side may restart ICE; perfect negotiation resolves any collision
    if (s == SlideConnectionState.disconnected) {
      _retry = Timer(const Duration(seconds: 4), () {
        if (_state == SlideConnectionState.disconnected && !_closed) _pc.restartIce();
      });
    }
    if (s == SlideConnectionState.failed) _pc.restartIce();
  }

  // ---- tracks

  Future<List<RTCRtpTransceiver>> _videoTransceivers() async {
    final all = await _pc.getTransceivers();
    return all.where((t) => (t.receiver.track?.kind ?? t.sender.track?.kind) == 'video').toList();
  }

  /// Push the client's current camera and screen tracks into the video slots.
  Future<void> refreshTracks() async {
    if (_closed || !_ready) return;
    _queue(_applyLocalTracks);
  }

  Future<void> _applyLocalTracks() async {
    await _setSlot(0, _host.camTrack);
    await _setSlot(1, _host.screenTrack);
  }

  Future<void> _setSlot(int slot, MediaStreamTrack? track) async {
    final ts = await _videoTransceivers();
    if (slot >= ts.length) return; // applied again once the slots exist
    final t = ts[slot];
    try {
      if (track != null) {
        final dir = await t.getDirection();
        if (dir == TransceiverDirection.RecvOnly || dir == TransceiverDirection.Inactive) {
          await t.setDirection(TransceiverDirection.SendRecv);
        }
      }
      if (t.sender.track?.id != track?.id) await t.sender.replaceTrack(track);
    } catch (e) {
      _host.onProblem(e);
    }
  }

  Future<void> _onTrack(RTCTrackEvent e) async {
    try {
      final track = e.track;
      MediaStream stream;
      if (e.streams.isNotEmpty) {
        stream = e.streams.first;
      } else {
        stream = await _host.rtc.createLocalMediaStream('slide-$id-${track.id}');
        await stream.addTrack(track, addToNative: false);
      }
      if (track.kind == 'audio') {
        _host.onRemoteTrack(id, TrackKind.audio, track, stream);
        return;
      }
      // first video slot = camera, second = screen (same order on both sides)
      final ts = await _videoTransceivers();
      var slot = ts.indexWhere((t) => t.receiver.track?.id == track.id);
      if (slot < 0) slot = _videoSeen;
      _videoSeen++;
      _host.onRemoteTrack(id, slot == 1 ? TrackKind.screen : TrackKind.camera, track, stream);
    } catch (err) {
      _host.onProblem(err);
    }
  }

  // ---- data channel: files and "meeting-end"

  bool get isOpen => !_closed && _ready && _dc.state == RTCDataChannelState.RTCDataChannelOpen;

  Future<void> sendText(String s) async {
    if (isOpen) await _dc.send(RTCDataChannelMessage(s));
  }

  Future<int> _buffered() async {
    try {
      return await _dc.getBufferedAmount();
    } catch (_) {
      return _dc.bufferedAmount ?? 0;
    }
  }

  Future<void> sendBytes(Uint8List data) async {
    while (isOpen && await _buffered() > (1 << 20)) {
      await Future<void>.delayed(const Duration(milliseconds: 5)); // back-pressure
    }
    if (!isOpen) return;
    await _dc.send(RTCDataChannelMessage.fromBinary(data));
    if (++_sent % 32 == 0) await Future<void>.delayed(const Duration(milliseconds: 1)); // for platforms that cannot report buffering
  }

  void _onChannelMessage(RTCDataChannelMessage m) {
    if (!m.isBinary) {
      Map<String, dynamic> j;
      try {
        j = asMap(jsonDecode(m.text));
      } catch (_) {
        return;
      }
      final t = j['t'];
      if (t == 'meta') {
        final size = (j['size'] as num?)?.toInt() ?? 0;
        if (size > 0 && size <= maxFileBytes) {
          var name = (j['name'] as String? ?? 'file').replaceAll(RegExp(r'[\\/\u0000-\u001f]'), '_');
          if (name.length > 120) name = name.substring(0, 120);
          _rx = _Rx(name, (j['type'] as String?) ?? '', size);
        } else {
          _rx = null;
        }
      } else if (t == 'meeting-end') {
        _host.onPeerMeetingEnd(id);
      } else if (t == 'end' && _rx != null) {
        final r = _rx!;
        _rx = null;
        _host.onFileProgress(id, r.name, 100);
        _host.onFile(id, r.name, r.type, concatBytes(r.parts, r.got));
      }
      return;
    }
    final r = _rx;
    final b = m.binary;
    if (r == null || r.got + b.length > r.size) return;
    r.parts.add(b);
    r.got += b.length;
    final pct = (r.got * 100) ~/ r.size;
    if (pct != r.last && pct < 100) {
      r.last = pct;
      _host.onFileProgress(id, r.name, pct);
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _retry?.cancel();
    if (!_ready) return; // _init closes the connection itself if it was still being created
    try {
      await _dc.close();
    } catch (_) {/* already closed */}
    try {
      await _pc.close();
    } catch (_) {/* already closed */}
  }
}
