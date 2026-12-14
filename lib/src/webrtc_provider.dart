import 'package:webrtc_interface/webrtc_interface.dart';

/// The WebRTC engine the SDK runs on. The default is [FlutterSlideWebRtc] (flutter_webrtc);
/// you can pass your own to `SlideClient(webrtc: ...)`, for example in tests.
abstract class SlideWebRtc {
  Future<RTCPeerConnection> createPeerConnection(Map<String, dynamic> configuration);
  Future<MediaStream> createLocalMediaStream(String label);
  Future<MediaStream> getUserMedia(Map<String, dynamic> constraints);
  Future<MediaStream> getDisplayMedia(Map<String, dynamic> constraints);
}
