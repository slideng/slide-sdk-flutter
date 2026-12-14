import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:slide_sdk/slide_sdk.dart';

void main() => runApp(const MaterialApp(home: JoinPage()));

class JoinPage extends StatefulWidget {
  const JoinPage({super.key});
  @override
  State<JoinPage> createState() => _JoinPageState();
}

class _JoinPageState extends State<JoinPage> {
  final name = TextEditingController(text: 'Ada');
  final room = TextEditingController(text: SlideClient.newRoomCode());
  String? error;

  Future<void> join() async {
    final client = SlideClient(); // https://slide.com.ng
    try {
      await client.join(room: room.text, name: name.text);
      if (!mounted) return;
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => CallPage(client: client)));
    } on SlideException catch (e) {
      setState(() => error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Slide')),
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Your name')),
            TextField(controller: room, decoration: const InputDecoration(labelText: 'Room code')),
            const SizedBox(height: 16),
            FilledButton(onPressed: join, child: const Text('Join')),
            if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: const TextStyle(color: Colors.red))),
          ]),
        ),
      );
}

class CallPage extends StatefulWidget {
  const CallPage({super.key, required this.client});
  final SlideClient client;
  @override
  State<CallPage> createState() => _CallPageState();
}

class _CallPageState extends State<CallPage> {
  SlideClient get slide => widget.client;
  final subs = <StreamSubscription<dynamic>>[];
  final remote = <String, RTCVideoRenderer>{}; // participant id -> camera renderer
  final local = RTCVideoRenderer();
  final messages = <ChatMessage>[];
  final input = TextEditingController();

  @override
  void initState() {
    super.initState();
    local.initialize();
    subs.addAll([
      slide.onTrack.listen((t) async {
        if (t.kind != TrackKind.camera) return; // audio plays by itself
        final r = remote[t.participant.id] ?? (remote[t.participant.id] = RTCVideoRenderer());
        await r.initialize();
        r.srcObject = t.stream;
        setState(() {});
      }),
      slide.onLocalTrack.listen((l) {
        if (l.kind == TrackKind.camera) setState(() => local.srcObject = l.stream);
      }),
      slide.onParticipantLeft.listen((p) {
        remote.remove(p.id)?.dispose();
        setState(() {});
      }),
      slide.onParticipantState.listen((_) => setState(() {})),
      slide.onChat.listen((m) => setState(() => messages.add(m))),
       slide.onMeetingEnded.listen((e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
        Navigator.of(context).pop();
      }),
    ]);
  }

  @override
  void dispose() {
    for (final s in subs) {
      s.cancel();
    }
    for (final r in remote.values) {
      r.dispose();
    }
    local.dispose();
    slide.leave();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(slide.room), actions: [
          IconButton(icon: Icon(slide.isMuted ? Icons.mic_off : Icons.mic), onPressed: () => setState(() => slide.setMuted(!slide.isMuted))),
          IconButton(
              icon: Icon(slide.isCameraOn ? Icons.videocam : Icons.videocam_off),
              onPressed: () async {
                slide.isCameraOn ? await slide.stopCamera() : await slide.startCamera();
                setState(() {});
              }),
        ]),
        body: Column(children: [
          Expanded(
            child: GridView.count(
              crossAxisCount: 2,
              children: [
                if (slide.isCameraOn) RTCVideoView(local, mirror: true),
                for (final p in slide.participants)
                  Stack(children: [
                    if (remote[p.id] != null && p.cam) RTCVideoView(remote[p.id]!) else const Center(child: Icon(Icons.person, size: 64)),
                    Positioned(left: 8, bottom: 8, child: Text('${p.name}${p.muted ? ' (muted)' : ''}', style: const TextStyle(color: Colors.white, backgroundColor: Colors.black54))),
                  ]),
              ],
            ),
          ),
          SizedBox(height: 90, child: ListView(children: [for (final m in messages) Text('${m.name}: ${m.text}')])),
          Row(children: [
            Expanded(child: TextField(controller: input, decoration: const InputDecoration(hintText: 'Message'))),
            IconButton(icon: const Icon(Icons.send), onPressed: () { slide.sendChat(input.text); input.clear(); }),
          ]),
        ]),
      );
}
