import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:webrtc_interface/webrtc_interface.dart';

import 'webrtc_provider.dart';

/// [SlideWebRtc] backed by the flutter_webrtc plugin (Android, iOS, web, macOS, Windows, Linux).
class FlutterSlideWebRtc implements SlideWebRtc {
  const FlutterSlideWebRtc();

  @override
  Future<RTCPeerConnection> createPeerConnection(Map<String, dynamic> configuration) => rtc.createPeerConnection(configuration);

  @override
  Future<MediaStream> createLocalMediaStream(String label) => rtc.createLocalMediaStream(label);

  @override
  Future<MediaStream> getUserMedia(Map<String, dynamic> constraints) => rtc.navigator.mediaDevices.getUserMedia(constraints);

  @override
  Future<MediaStream> getDisplayMedia(Map<String, dynamic> constraints) => rtc.navigator.mediaDevices.getDisplayMedia(constraints);
}

/// Mobile conveniences that need the flutter_webrtc plugin.
class SlideFlutterHelpers {
  const SlideFlutterHelpers._();

  /// Route call audio to the loudspeaker (true) or the earpiece (false). Android and iOS only.
  static Future<void> setSpeakerphoneOn(bool on) => rtc.Helper.setSpeakerphoneOn(on);

  /// Flip between the front and back camera. Pass the camera track from `onLocalTrack`.
  static Future<bool> switchCamera(MediaStreamTrack cameraTrack) => rtc.Helper.switchCamera(cameraTrack);
}
