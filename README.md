# Slide SDK for Flutter

Flutter SDK for **[Slide](https://slide.com.ng)** audio and video meetings. Add calls to your Flutter app on **Android, iOS, web, macOS, Windows and Linux**. People using the Slide web app, Android, Swing, Node and Flutter can all be in the same room.

[![pub package](https://img.shields.io/pub/v/slide_sdk.svg)](https://pub.dev/packages/slide_sdk)
[![License](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)

> **Status:** release candidate `1.0.0-rc.1`. The API may change before `1.0.0`. See [Verification status](#verification-status) for what has and has not been tested on real devices.

## Contents

[Features](#features) · [Install](#install) · [Platform setup](#platform-setup) · [Quick start](#quick-start) · [Concepts](#concepts) · [API reference](#api-reference) · [Recipes](#recipes) · [Privacy and AI notes](#privacy-and-ai-notes) · [Server requirements](#server-requirements) · [Troubleshooting](#troubleshooting) · [Verification status](#verification-status) · [Development](#development) · [Publishing](#publishing-maintainers)

## Features

- Audio calls, camera video and screen sharing
- Room chat, raise hand, mute, and peer-to-peer file transfer (up to 25 MB)
- Host controls: mute everyone, end the meeting for all
- AI meeting notes: the room creator is emailed a summary, decisions and action items
- Plain Dart `Stream`s for every event, works with any state management
- Built on [`flutter_webrtc`](https://pub.dev/packages/flutter_webrtc) and [`socket_io_client`](https://pub.dev/packages/socket_io_client)

## Install

```bash
flutter pub add slide_sdk flutter_webrtc
```

(`flutter_webrtc` is also what provides `RTCVideoView` for showing video.) Then follow [Platform setup](#platform-setup).

## Platform setup

The SDK uses the camera and microphone through `flutter_webrtc`, so the platform setup is the same as for that plugin. See its [documentation](https://github.com/flutter-webrtc/flutter-webrtc#functionality) for the full details. The essentials:

### Android

`android/app/src/main/AndroidManifest.xml`:

```xml
<uses-feature android:name="android.hardware.camera" />
<uses-feature android:name="android.hardware.camera.autofocus" />
<uses-permission android:name="android.permission.INTERNET" />
<uses-permission android:name="android.permission.CAMERA" />
<uses-permission android:name="android.permission.RECORD_AUDIO" />
<uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS" />
<uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
<uses-permission android:name="android.permission.CHANGE_NETWORK_STATE" />
<uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
```

Set `minSdkVersion 21` or higher in `android/app/build.gradle`. Request the camera and microphone permissions at runtime before calling `join` and `startCamera` (for example with the `permission_handler` package).

**Screen sharing on Android** needs a foreground service of type `mediaProjection` running before you call `startScreenShare()`. Add `FOREGROUND_SERVICE` and `FOREGROUND_SERVICE_MEDIA_PROJECTION` permissions and a service with `android:foregroundServiceType="mediaProjection"`. The `flutter_webrtc` README describes the setup.

### iOS

`ios/Runner/Info.plist`:

```xml
<key>NSCameraUsageDescription</key>
<string>Your camera is used for video calls.</string>
<key>NSMicrophoneUsageDescription</key>
<string>Your microphone is used for calls.</string>
```

iOS 13 or later. Screen sharing on iOS needs a broadcast upload extension (see the `flutter_webrtc` documentation).

### macOS

Add to both `DebugProfile.entitlements` and `Release.entitlements`:

```xml
<key>com.apple.security.network.client</key><true/>
<key>com.apple.security.device.camera</key><true/>
<key>com.apple.security.device.audio-input</key><true/>
```

### Web, Windows, Linux

Nothing extra for Windows and Linux. On the web the page must be served over **HTTPS** (or `localhost`) for camera and microphone access. See [Server requirements](#server-requirements) for CORS.

## Quick start

```dart
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:slide_sdk/slide_sdk.dart';

final slide = SlideClient();                       // https://slide.com.ng

slide.onChat.listen((m) => print('${m.name}: ${m.text}'));
slide.onParticipantJoined.listen((p) => print('${p.name} joined'));

final remoteView = RTCVideoRenderer();
await remoteView.initialize();
slide.onTrack.listen((t) {
  if (t.kind == TrackKind.camera) remoteView.srcObject = t.stream;   // remote audio plays by itself
});

try {
  final joined = await slide.join(room: 'weekly-sync', name: 'Ada');
  print('Invite: ${joined.inviteLink}');
  await slide.startCamera();
  slide.sendChat('Hello everyone');
} on SlideException catch (e) {
  print(e.message);                                // friendly, safe to show to the user
}

// in your widget tree:
RTCVideoView(remoteView)
```

A complete runnable app is in [`example/`](example). Remember to call `slide.leave()` when the screen closes.

## Concepts

- **Room:** a meeting identified by a code of 3 to 40 characters from `a-z`, `0-9` and `-`. A room holds up to 8 people by default (a server setting).
- **Invite link:** `https://slide.com.ng/meet/<room-code>`. It opens the Slide web app. `client.inviteLink` gives the link for the current room.
- **Participant:** someone else in the room. The SDK updates `muted`, `hand`, `cam` and `sharing` on the same object in place, and emits `onParticipantState`.
- **Slots:** every participant has a microphone, a camera and a screen slot. Turning your camera on or off swaps the track in its slot.
- **Host:** the person who created the room. Only the host can `muteAll()` and `endMeeting()`. If the host leaves, hosting passes to someone else (`onHostChanged`).
- **Single use:** a `SlideClient` is one seat in one meeting. After `leave()`, `close()` or the end of a meeting, create a new one.
- **Transport:** signaling goes through the Slide server. Audio, video and files go directly between participants over WebRTC.

## API reference

### `SlideClient({server, webrtc})`

| Parameter | Default | |
|---|---|---|
| `server` | `https://slide.com.ng` | Your Slide server |
| `webrtc` | `FlutterSlideWebRtc()` | The WebRTC engine. Replace it in tests with your own `SlideWebRtc` |

### `join(...)` returns `Future<JoinResult>`

| Parameter | |
|---|---|
| `room` | Room code (required) |
| `name` | Display name, up to 24 characters (required) |
| `email` | Optional. The room creator's address receives the AI notes |
| `audio` | `false` joins without a microphone (you start muted). Default `true` |
| `audioConstraints` | Override the microphone constraints |
| `micTrack` | Use your own microphone track |

`JoinResult` has `id`, `hostId`, `isHost`, `peers` (people already in the room) and `inviteLink`. It throws a [`SlideException`](#errors).

### Methods

| Method | |
|---|---|
| `setMuted(bool)` | Mute or unmute your microphone |
| `setHandRaised(bool)` | Raise or lower your hand |
| `sendChat(String)` | Send a chat message |
| `startCamera({constraints})` / `stopCamera()` | Camera on or off |
| `startScreenShare()` / `stopScreenShare()` | Share the screen. One sharer per room |
| `setCameraTrack(track?)` / `setScreenTrack(track?)` | Use your own tracks |
| `sendFile(bytes, {name, type, onProgress})` | Send a file to everyone connected. Returns the number of recipients |
| `sendAudioClip(bytes, {mime})` | Send a clip for the AI notes (see [Privacy](#privacy-and-ai-notes)) |
| `muteAll()` | Host only |
| `endMeeting()` | Host only. Resolves once the notes are written and emailed |
| `leave()` / `close()` | Leave and release everything |
| `getStream(participantId, kind)` | Latest remote `MediaStream` for `audio`, `camera` or `screen` |

### Properties

`id`, `room`, `hostId`, `isHost`, `self`, `participants`, `isMuted`, `isHandRaised`, `isCameraOn`, `isSharingScreen`, `inviteLink`.
Static: `SlideClient.newRoomCode()`, `SlideClient.isValidRoomCode(code)`, `SlideClient.inviteLinkFor(room, [server])`.

### Streams

All are broadcast streams.

| Stream | Emits |
|---|---|
| `onParticipantJoined`, `onParticipantLeft` | `Participant` |
| `onParticipantState` | `Participant` whose mute, hand, camera or screen-share state changed |
| `onHostChanged` | the new host's id |
| `onChat` | `ChatMessage` (`id`, `name`, `text`, `ts`, `mine`) |
| `onTrack` | `SlideRemoteTrack` (`participant`, `kind`, `track`, `stream`) for a remote microphone, camera or screen |
| `onLocalTrack` | `SlideLocalTrack` (`kind`, `track` or null, `stream`) for your own previews |
| `onPeerState` | `SlidePeerState` (`participant`, `state`): `initial`, `connecting`, `connected`, `disconnected`, `failed`, `closed` |
| `onFileProgress` | `SlideFileProgress` (`from`, `name`, `percent`) |
| `onFile` | `ReceivedFile` (`from`, `name`, `size`, `type`, `data`) |
| `onForceMute` | who muted everyone. You are muted already |
| `onShareDenied` | name of the person already sharing |
| `onMeetingEnding`, `onMeetingEnded` | the host is ending the meeting / `MeetingEnd` (`guest`, `notesSent`, `to`, `message`) |
| `onDisconnected` | reason the server connection was lost |
| `onError` | non-fatal problems |

### Errors

Methods throw `SlideException` with a friendly `message` and a stable `code`:

`invalid-room`, `invalid-name`, `mic-error`, `unreachable`, `rejected` (for example room full or link expired), `timeout`, `reused`, `not-joined`, `camera-error`, `screen-error`, `file-size`, `not-host`.

## Recipes

### Show everyone's video

```dart
final renderers = <String, RTCVideoRenderer>{};

slide.onTrack.listen((t) async {
  if (t.kind == TrackKind.audio) return;              // audio plays by itself
  final key = '${t.participant.id}|${t.kind.name}';
  final r = renderers[key] ??= RTCVideoRenderer();
  await r.initialize();
  r.srcObject = t.stream;
  setState(() {});
});

slide.onParticipantLeft.listen((p) {
  for (final k in ['camera', 'screen']) renderers.remove('${p.id}|$k')?.dispose();
  setState(() {});
});
```

Use `Participant.cam` and `Participant.sharing` (with `onParticipantState`) to decide when to show a tile or an avatar.

### Local preview

```dart
final preview = RTCVideoRenderer()..initialize();
slide.onLocalTrack.listen((l) {
  if (l.kind == TrackKind.camera) preview.srcObject = l.stream;
});
```

### Speakerphone and camera flip (mobile)

```dart
await SlideFlutterHelpers.setSpeakerphoneOn(true);
await SlideFlutterHelpers.switchCamera(cameraTrack);   // the track from onLocalTrack
```

### Send and receive files

```dart
// send (for example bytes from file_picker)
await slide.sendFile(bytes, name: 'agenda.pdf', type: 'application/pdf', onProgress: (p) => print('$p%'));

// receive
slide.onFileProgress.listen((p) => print('${p.name}: ${p.percent}%'));
slide.onFile.listen((f) async {
  await File('${dir.path}/${f.name}').writeAsBytes(f.data);
});
```

Small `.txt`, `.csv`, `.pdf`, `.docx` and `.pptx` files are also passed to the server for the AI notes.

### Host controls

```dart
if (slide.isHost) {
  slide.muteAll();
  final end = await slide.endMeeting();   // waits for notes to be written and emailed
  print(end.message);
}
```

### Provide your own WebRTC engine (tests)

```dart
class FakeRtc implements SlideWebRtc { /* ... */ }
final slide = SlideClient(webrtc: FakeRtc());
```

## Privacy and AI notes

- The Slide server can transcribe meeting audio and email the room creator a summary. **On Flutter the SDK does not record audio by itself** (there is no portable recorder in `flutter_webrtc`). Nothing is sent for the notes unless you capture audio with a recorder package and pass roughly 10 second WAV or WebM clips to `sendAudioClip`.
- If you do, tell your users, and skip clips while the user is muted.
- Small text-like files you send (`.txt`, `.csv`, `.pdf`, `.docx`, `.pptx`) are also sent to the server for the notes.
- The `email` you pass to `join` is only used if you are the first person in the room (the creator).

## Server requirements

These are settings on the Slide server, not the SDK:

- **CORS (web builds only):** a Flutter web app hosted on **another website** needs the server started with `CORS_ORIGIN=https://your-site.com`. Android, iOS and desktop apps are not affected.
- **TURN:** calls between people on different networks often fail without a TURN server. Set `TURN_SECRET` and `TURN_URLS` on the server.
- **Room size:** `MAX_PER_ROOM` (default 8). **Link expiry:** `LINK_TTL_HOURS` (default 24).

Use your own deployment with `SlideClient(server: 'https://meet.example.com')`.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `mic-error` on join | Grant the microphone permission before `join`, or join with `audio: false` |
| `unreachable` | No network, or (web) the server's CORS setting does not allow your site |
| Connects on one network but not across networks | Configure a TURN server on the Slide server |
| No remote video | Handle `onTrack` and set the renderer's `srcObject`. Remember `await renderer.initialize()` |
| No sound on iOS or Android | Try `SlideFlutterHelpers.setSpeakerphoneOn(true)` and check the device volume |
| Screen share fails on Android | Start a `mediaProjection` foreground service first (see Platform setup) |
| "This meeting link has expired" | Links expire after `LINK_TTL_HOURS`. Start a new room |
| `Error: reused` | Create a new `SlideClient` for every meeting |

## Verification status

This is a release candidate. Please read this before shipping it.

**Checked:**
- The platform-independent core compiles cleanly with `dart analyze` against the real `webrtc_interface` types.
- The client logic was exercised with a scripted server and a fake WebRTC engine (30 checks): room validation, join and the first offer, slot layout (microphone, camera, screen), answers, ICE relay, chat, participant state, host changes, force-mute, camera start, byte-exact file receive with file-name sanitising and size limits, host-announced meeting end, and clean shutdown.
- The `flutter_webrtc` bindings were written against the plugin's source.

**Not yet checked:**
- No calls were run on real devices or against `https://slide.com.ng` from Flutter. Test a call between Flutter and the Slide web app, in both directions, on at least one Android and one iOS device before releasing.
- The example app and `FlutterSlideWebRtc` were not compiled in a Flutter project.
- Behaviour is platform dependent: when your device is the one that **answers** (someone joins after you), your first camera start triggers one extra negotiation round, because the video slots come from the other side's offer.

Please open an issue with the platform and logs if a call fails.

## Development

```bash
git clone https://github.com/slideng/slide-sdk-flutter.git
cd slide-sdk-flutter
flutter pub get
flutter analyze
flutter test
cd example && flutter run
```

```
lib/src/client.dart                  SlideClient: join, controls, files, events
lib/src/peer.dart                    One WebRTC connection: negotiation, slots, data channel
lib/src/webrtc_provider.dart         The SlideWebRtc interface
lib/src/flutter_webrtc_provider.dart The flutter_webrtc implementation and mobile helpers
lib/src/types.dart                   Public types and SlideException
```

## Publishing (maintainers)

1. Check the package name is free on pub.dev, or rename it in `pubspec.yaml`.
2. `dart pub publish --dry-run` and fix any warnings.
3. `dart pub publish`. Sign in with a Google account that owns a verified publisher (recommended: `slide.com.ng`).
4. Pre-release versions such as `1.0.0-rc.1` are not chosen by default, so users opt in with `slide_sdk: ^1.0.0-rc.1`.

A published version can never be changed or removed (it can only be retracted), so fix mistakes with a new version.

## License

Apache License 2.0. See [LICENSE](LICENSE).
