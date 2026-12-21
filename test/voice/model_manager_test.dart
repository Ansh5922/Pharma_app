import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:chemist_voice/features/voice/data/model_manager.dart';
import 'package:chemist_voice/features/voice/data/speech_engine.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_native/voice_native.dart';

class FakeDevice implements DeviceNative {
  FakeDevice(this.free);
  final int free;
  @override
  Future<int> freeBytes(String path) async => free;
  @override
  Future<bool> beep() async => true;
}

/// Serves [body]; honours Range; can cut the first response short.
class TestServer {
  TestServer(this.body, {this.cutFirstAt});
  final Uint8List body;
  final int? cutFirstAt;
  late HttpServer _s;
  final ranges = <String?>[];
  int _requests = 0;

  Future<String> start() async {
    _s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _s.listen((req) async {
      final range = req.headers.value(HttpHeaders.rangeHeader);
      ranges.add(range);
      final first = _requests++ == 0;
      var from = 0;
      if (range != null) {
        from = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
        req.response.statusCode = HttpStatus.partialContent;
      }
      final end = first && cutFirstAt != null ? cutFirstAt! : body.length;
      req.response.contentLength = body.length - from;
      if (end < body.length) {
        // Simulate the network dropping mid-download.
        final socket = await req.response.detachSocket();
        socket.add(body.sublist(from, end));
        await socket.flush();
        socket.destroy();
        return;
      }
      req.response.add(body.sublist(from));
      await req.response.close();
    });
    return 'http://127.0.0.1:${_s.port}/model.zip';
  }

  Future<void> stop() => _s.close(force: true);
}

Uint8List fakeModelZip(String name) {
  final a = Archive()
    ..addFile(ArchiveFile.string('$name/conf/model.conf', '--sample-frequency=16000'))
    ..addFile(ArchiveFile.string('$name/am/final.mdl', 'x' * 5000))
    ..addFile(ArchiveFile.string('$name/README', 'test model'));
  return ZipEncoder().encodeBytes(a);
}

VoskModelSpec spec(String url, Uint8List zip, {String? md5sum}) => VoskModelSpec(
      name: 'vosk-test',
      language: VoiceLanguage.hindi,
      url: url,
      md5: md5sum ?? md5.convert(zip).toString(),
      bytes: zip.length,
    );

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('models'));
  tearDown(() => dir.delete(recursive: true));

  test('downloads, verifies, unpacks and reports installed', () async {
    final zip = fakeModelZip('vosk-test');
    final server = TestServer(zip);
    final url = await server.start();
    addTearDown(server.stop);
    final mm = ModelManager(dir.path, device: FakeDevice(1 << 40));
    final m = spec(url, zip);
    expect(await mm.installedPath(m), isNull);
    final stages = <String>{};
    final path = await mm.install(m, onProgress: (p) => stages.add(p.stage));
    expect(File('$path/conf/model.conf').existsSync(), isTrue);
    expect(await mm.installedPath(m), path);
    expect(stages, containsAll(['verify', 'unpack']));
    expect(File('${dir.path}/vosk-test.zip').existsSync(), isFalse, reason: 'zip removed after unpacking');

    await mm.delete(m);
    expect(await mm.installedPath(m), isNull);
  });

  test('a dropped connection resumes from where it stopped', () async {
    final zip = fakeModelZip('vosk-test');
    final server = TestServer(zip, cutFirstAt: zip.length ~/ 2);
    final url = await server.start();
    addTearDown(server.stop);
    final mm = ModelManager(dir.path, device: FakeDevice(1 << 40))..stallTimeout = const Duration(seconds: 2);
    final m = spec(url, zip);
    await expectLater(mm.install(m), throwsA(isA<ModelDownloadException>()));
    final path = await mm.install(m);
    expect(await mm.installedPath(m), path);
    expect(server.ranges.last, 'bytes=${zip.length ~/ 2}-');
  });

  test('a damaged download is rejected and deleted', () async {
    final zip = fakeModelZip('vosk-test');
    final server = TestServer(zip);
    final url = await server.start();
    addTearDown(server.stop);
    final mm = ModelManager(dir.path, device: FakeDevice(1 << 40));
    final m = spec(url, zip, md5sum: '0' * 32);
    await expectLater(
      mm.install(m),
      throwsA(isA<ModelDownloadException>().having((e) => e.message, 'message', contains('damaged'))),
    );
    expect(await mm.installedPath(m), isNull);
    expect(dir.listSync().whereType<File>(), isEmpty);
  });

  test('low storage is refused before downloading', () async {
    final zip = fakeModelZip('vosk-test');
    final mm = ModelManager(dir.path, device: FakeDevice(zip.length));
    await expectLater(
      mm.install(spec('http://127.0.0.1:9/never', zip)),
      throwsA(isA<ModelDownloadException>().having((e) => e.message, 'message', contains('Not enough storage'))),
    );
  });

  test('no internet gives a plain message', () async {
    final zip = fakeModelZip('vosk-test');
    final mm = ModelManager(dir.path, device: FakeDevice(1 << 40));
    // Port 9 (discard) on loopback: connection refused, like being offline.
    await expectLater(
      mm.install(spec('http://127.0.0.1:9/model.zip', zip)),
      throwsA(isA<ModelDownloadException>().having((e) => e.message, 'message', contains('internet'))),
    );
  });

  test('a zip that is not a speech model is rejected', () async {
    final a = Archive()..addFile(ArchiveFile.string('something/else.txt', 'hello'));
    final zip = ZipEncoder().encodeBytes(a);
    final server = TestServer(zip);
    final url = await server.start();
    addTearDown(server.stop);
    final mm = ModelManager(dir.path, device: FakeDevice(1 << 40));
    await expectLater(
      mm.install(spec(url, zip)),
      throwsA(isA<ModelDownloadException>().having((e) => e.message, 'message', contains('not valid'))),
    );
  });
}
