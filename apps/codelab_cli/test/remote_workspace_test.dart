// D2, D5 add-client-remote-workspace. Проверяем через публичную точку
// входа, включая порядок проверки аргументов и сохранение профилей.
import 'dart:convert';
import 'dart:io';

import 'package:codelab_cli/codelab_cli.dart';
import 'package:test/test.dart';

import 'support/fake_cli_io.dart';

void main() {
  late Directory home;
  late File profiles;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('cli_remote_');
    profiles = File('${home.path}/profiles.json');
  });
  tearDown(() => home.delete(recursive: true));

  Future<FakeCliIo> run(List<String> args, {int expected = 0}) async {
    final io = FakeCliIo();
    final code = await runCodelab(
      args,
      io: io,
      environment: {'CODELAB_HOME': home.path},
    );
    expect(code, expected, reason: io.stderrText);
    if (expected == 64) {
      expect(io.stdoutText, isEmpty);
      expect(io.stderrText, isNotEmpty);
    }
    return io;
  }

  test('usage describes the remote directory and agent requirements', () async {
    final usage = (await run(['--help'])).stdoutText;
    expect(usage, contains('--remote-cwd'));
    expect(usage, contains('--local-exec'));
  });

  for (final (type, address, cwd) in [
    ('remoteStdio', 'stdio:ssh -T host --token hidden-arg', '/srv/My App'),
    ('remoteWebSocket', 'wss://host/acp?t=hidden-arg', r'C:\srv\Проект'),
  ]) {
    test('$type has a fixed remote path and can be removed', () async {
      final added = await run([
        'profiles',
        'add',
        'build',
        address,
        '--remote-cwd',
        cwd,
      ]);
      expect(added.stderrText, contains('Desktop'));
      final bytes = await profiles.readAsString();
      final json = jsonDecode(bytes) as Map<String, Object?>;
      final entry =
          (json['profiles']! as List<Object?>).single! as Map<String, Object?>;
      expect(entry['type'], type);
      expect(entry['remoteCwd'], cwd);
      expect(entry['instanceId'], matches(RegExp(r'^[a-f0-9]{32}$')));
      if (type == 'remoteStdio') {
        expect(entry['runInProjectDirectory'], isFalse);
      }
      for (final args in [
        ['profiles', 'list'],
        ['profiles', 'show', 'build'],
      ]) {
        final io = await run(args);
        expect(io.stdoutText, contains(cwd));
        expect(io.stdoutText.toLowerCase(), contains('remote'));
        expect(io.stdoutText + io.stderrText, isNot(contains('hidden-arg')));
      }
      for (final flag in ['-C', '--cwd', '--remote-cwd']) {
        await run(['-a', 'build', flag, '/other', '-p', 'hi'], expected: 64);
      }
      expect(await profiles.readAsString(), bytes);
      await run(['profiles', 'remove', 'build']);
      expect(
        (await run(['profiles', 'list'])).stdoutText,
        isNot(contains(cwd)),
      );
    });
  }

  for (final args in [
    ['-p', 'hi'],
    ['-a', 'embedded', '-p', 'hi'],
    ['-a', 'default', '-p', 'hi'],
    ['-a', 'stdio:no-agent', '-C', '.', '-p', 'hi'],
    ['config', 'check'],
    ['test-scenario', 'fixture'],
    ['profiles', 'list'],
    ['profiles', 'add', 'build', 'embedded'],
    ['profiles', 'add', 'build', 'stdio:no-agent', '--cwd', '.'],
  ]) {
    test('remote conflict with $args fails before saving', () async {
      await run([...args, '--remote-cwd', '/srv/project'], expected: 64);
      expect(profiles.existsSync(), isFalse);
    });
  }

  test('invalid paths are rejected before launching or saving', () async {
    for (final path in ['relative', '/', '/a/../b', '/a\x1b[2J']) {
      await run([
        'profiles',
        'add',
        'x',
        'stdio:no-agent',
        '--remote-cwd',
        path,
      ], expected: 64);
      await run([
        '-a',
        'stdio:no-agent',
        '--remote-cwd',
        path,
        '-p',
        'hi',
      ], expected: 64);
    }
    expect(profiles.existsSync(), isFalse);
  });
}
