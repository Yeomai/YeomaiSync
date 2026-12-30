import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yeomai_sync/microphone/mic_io.dart';
import 'package:yeomai_sync/model/device_presence.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('direct audio excludes public addresses', () {
    for (final address in ['10.0.0.2', '172.16.1.3', '192.168.1.2']) {
      expect(privateAddress(address), isTrue);
    }
    for (final address in [
      '8.8.8.8',
      '172.32.1.2',
      'example.org',
      '2001:db8::4',
    ]) {
      expect(privateAddress(address), isFalse);
    }
  });
  for (final relay in [true, false]) {
    test(
      'relay=$relay signed call waits for approval then recovers PCM, mutes and ends',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final ed = Ed25519();
        final a = await ed.newKeyPair(), b = await ed.newKeyPair();
        Future<String> Function(String) signer(KeyPair key) =>
            (value) async => base64Url.encode(
              (await ed.sign(utf8.encode(value), keyPair: key)).bytes,
            );
        final phone = Microphone.forTesting(false, signer(a)),
            pc = Microphone.forTesting(true, signer(b));
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final writes = <Uint8List>[];
        final previews = <bool>[];
        var starts = 0;
        messenger.setMockMethodCallHandler(Microphone.native, (call) async {
          if (call.method == 'preview') previews.add(call.arguments as bool);
          if (call.method == 'start') starts++;
          if (call.method == 'write') writes.add(call.arguments as Uint8List);
          return null;
        });
        addTearDown(() async {
          phone.reset();
          pc.reset();
          await server.close(force: true);
          messenger.setMockMethodCallHandler(Microphone.native, null);
        });
        Future<DevicePresence> device(String id, SimpleKeyPair key) async =>
            DevicePresence(
              id: id,
              name: id,
              platform: id == 'pc' ? 'windows' : 'ios',
              online: true,
              current: false,
              lastSeenAt: null,
              publicKey: base64Url.encode((await key.extractPublicKey()).bytes),
              keyGeneration: 1,
              trustedAt: DateTime.now(),
              host: '192.168.1.2',
              port: 1234,
              localNetwork: LocalNetworkState.available,
            );
        final target = await device('pc', b);
        final url = 'ws://127.0.0.1:${server.port}';
        phone.configure('phone', url, 'mobile');
        pc.configure('pc', url, 'desktop');
        phone.update([target]);
        pc.update([await device('phone', a)]);
        WebSocket? listener;
        server.listen((r) async {
          final ws = await WebSocketTransformer.upgrade(r);
          if (!relay) {
            await pc.incoming(ws, 'phone');
            return;
          }
          expect(r.headers.value('X-Yeomai-Audio'), '1');
          if (r.headers.value('X-Yeomai-Target') == null) {
            listener = ws;
            return;
          }
          final receiver = listener!;
          receiver.add(jsonEncode({'peer': 'phone'}));
          ws.add(jsonEncode({'peer': 'pc'}));
          ws.listen(receiver.add, onDone: receiver.close);
          receiver.listen(ws.add, onDone: ws.close);
        });
        phone.dialLocal = (_) async {
          if (relay) throw const SocketException('LAN unavailable');
          return WebSocket.connect(url);
        };
        Future<void> until(bool Function() check) async {
          for (int i = 0; i < 200 && !check(); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(
            check(),
            isTrue,
            reason: '${phone.stage} ${phone.error}, ${pc.stage} ${pc.error}',
          );
        }

        if (relay) {
          pc.enableRelay();
          phone.enableRelay();
          await until(() => listener != null);
        }
        {
          final rejected = phone.request(target);
          await until(() => pc.stage == MicStage.pending);
          final oldListener = listener;
          pc.decline();
          await rejected.timeout(const Duration(seconds: 3));
          expect(phone.error, '电脑已拒绝连接');
          if (relay) await until(() => listener != oldListener && pc.listening);
          expect(starts, 0);
        }
        final call = phone.request(target);
        await until(() => pc.stage == MicStage.pending);
        expect(starts, 0);
        expect(phone.local, !relay);
        expect(pc.local, !relay);
        await pc.accept();
        await until(() => phone.stage == MicStage.live);
        expect(starts, 2);
        final pcm = Uint8List.fromList(List.generate(640, (i) => i % 256));
        Future<void> send() async {
          await messenger.handlePlatformMessage(
            'yeomai/audio',
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('pcm', pcm),
            ),
            (_) {},
          );
        }

        await send();
        await until(() => writes.isNotEmpty);
        expect(writes.single, pcm);
        phone.toggle();
        await until(() => pc.muted);
        await send();
        phone.toggle();
        await until(() => !pc.muted);
        expect(writes, hasLength(1));
        expect(pc.preview, isFalse);
        await pc.setPreview(true);
        expect(pc.preview, isTrue);
        pc.setVolume(200);
        pcm.setAll(0, [0, 64, 0, 128, 10, 0]);
        await send();
        await until(() => writes.length == 2);
        expect(writes.last.take(6), [255, 127, 0, 128, 20, 0]);
        await pc.setPreview(false);
        expect(previews, [true, false]);
        pc.setVolume(0);
        await send();
        await until(() => writes.length == 3);
        expect(writes.last, everyElement(0));
        await pc.setPreview(true);
        if (relay) {
          pc.update([]);
          expect(pc.error, '设备已离线或身份已变更');
        } else {
          pc.end();
        }
        await call.timeout(const Duration(seconds: 3));
        expect(pc.preview, isFalse);
        expect(phone.active, isFalse);
      },
    );
  }
}
