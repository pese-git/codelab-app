// add-client-remote-workspace, D2. CLI и Desktop читают один profiles.json.
import 'dart:convert';
import 'dart:io';

import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_client_io/codelab_client_io.dart';
import 'package:test/test.dart';

const _legacy = {
  'type': 'webSocket',
  'id': 'local',
  'label': 'Local',
  'uri': 'wss://dev.example',
};
const _remote = {
  'uri': 'wss://dev.example',
  'label': 'Dev',
  'type': 'remoteWebSocket',
  'id': 'dev',
  'remoteCwd': '/srv/dev',
  'instanceId': '00112233445566778899aabbccddeeff',
};

void main() {
  late File file;
  late JsonFileProfileStore store;
  final ws = WebSocketProfile(
    id: 'dev',
    label: 'Dev',
    uri: Uri.parse('wss://dev.example'),
    tokenRef: 'env:DEV_TOKEN',
    remoteCwd: RemoteCwd.parse('/srv/dev'),
  );
  final ssh = StdioProfile(
    id: 'shell',
    label: 'SSH',
    command: 'ssh',
    args: const ['-T', 'host'],
    remoteCwd: RemoteCwd.parse('C:/code'),
  );

  setUp(() async {
    final tmp = await Directory.systemTemp.createTemp('remote_profiles_');
    addTearDown(() => tmp.delete(recursive: true));
    file = File('${tmp.path}/profiles.json');
    store = JsonFileProfileStore(file.path);
  });

  Future<List<Object?>> records() async {
    final json = jsonDecode(await file.readAsString()) as Map<String, Object?>;
    expect(json['version'], 1);
    return json['profiles']! as List<Object?>;
  }

  test('local entries retain order and values across remote edits', () async {
    final old = [
      _legacy,
      {..._legacy, 'id': 'legacy:two'},
    ];
    final original = jsonEncode({'version': 1, 'profiles': old});
    await file.writeAsString(original);
    final before = await store.load();
    expect(before.every((p) => !p.isRemote), isTrue);
    expect(await file.readAsString(), original);

    await store.save(ws);
    await store.save(ssh);
    final saved = await store.load();
    expect(saved.take(2), before);
    expect(saved[2], ws.copyWith(instanceId: saved[2].instanceId));
    expect(saved[3], ssh.copyWith(instanceId: saved[3].instanceId));
    for (final profile in saved.skip(2)) {
      expect(profile.instanceId, matches(RegExp(r'^[0-9a-f]{32}$')));
    }
    expect(saved[2].instanceId, isNot(saved[3].instanceId));
    final entries = await records();
    expect(entries[2], containsPair('type', 'remoteWebSocket'));
    expect(entries[2], containsPair('tokenRef', 'env:DEV_TOKEN'));
    expect(entries[3], containsPair('type', 'remoteStdio'));
    expect(entries[3], containsPair('runInProjectDirectory', false));

    final renamed = saved[2].copyWith(label: 'New');
    await store.save(renamed);
    expect(await store.load(), [...before, renamed, saved.last]);
    await store.remove('dev');
    await store.remove('shell');
    expect(await records(), old);
  });

  test(
    'creation returns the persisted identity and refuses collisions',
    () async {
      final saved = await store.create(ws);
      expect(saved.instanceId, isNotNull);
      expect((await store.load()).single, saved);
      await expectLater(
        store.create(ssh.copyWith(id: ws.id)),
        throwsFormatException,
      );
      expect((await store.load()).single, saved);
    },
  );

  test('replacement and recreation cannot reuse the old instance', () async {
    await store.save(ws);
    final first = (await store.load()).single as WebSocketProfile;
    await store.save(first.copyWith(uri: Uri.parse('wss://other.example')));
    final second = (await store.load()).single as WebSocketProfile;
    expect(second.instanceId, isNot(first.instanceId));
    await store.save(second.copyWith(remoteCwd: RemoteCwd.parse('/other')));
    final third = (await store.load()).single;
    expect(third.instanceId, isNot(second.instanceId));
    await store.remove('dev');
    await store.save(third);
    expect((await store.load()).single.instanceId, isNot(third.instanceId));
  });

  test('invalid or ambiguous records block all mutations', () async {
    for (final invalid in [
      {..._legacy, 'id': 'DEV'},
      {..._legacy, 'id': 'dev'},
      {..._legacy, 'remoteCwd': null},
      {..._legacy, 'remoteCwd': '/srv'},
      {..._remote, 'id': 'other', 'remoteCwd': '..'},
      {..._remote, 'id': 'other', 'instanceId': 'bad'},
      {..._remote, 'id': 'other'}..remove('instanceId'),
      {..._remote, 'id': 'other'}..remove('remoteCwd'),
      {
        ..._remote,
        'id': 'other',
        'type': 'remoteStdio',
        'command': 'ssh',
        'args': <String>[],
        'env': <String, String>{},
        'runInProjectDirectory': true,
      },
    ]) {
      final raw = jsonEncode({
        'version': 1,
        'profiles': [_remote, invalid],
      });
      await file.writeAsString(raw);
      await expectLater(store.load(), throwsFormatException);
      await expectLater(store.save(ssh), throwsFormatException);
      await expectLater(store.remove('dev'), throwsFormatException);
      expect(await file.readAsString(), raw);
    }
  });

  test('failed rename cleans up the staged remote profile', () async {
    await Directory(file.path).create();
    await expectLater(store.save(ssh), throwsA(isA<FileSystemException>()));
    expect(await file.parent.list().map((e) => e.path).toList(), [file.path]);
  });
}
