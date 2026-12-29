import 'dart:io';

import 'package:codelab_agent/codelab_agent.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart' show localHostPaths;
import 'package:test/test.dart';

/// Границы режима до сборки хоста и открытия сокета (add-agent-remote-exec,
/// D1–D3). Пути нужны в обеих формах даже на macOS с /tmp → /private/tmp.
void main() {
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('agent_roots_');
    addTearDown(() => temp.delete(recursive: true));
  });

  ServeOptions parse(List<String> flags) => parseServeArgs(
    ['serve', ...flags],
    environment: {'CODELAB_HOME': temp.path},
  );

  Matcher usage(String message) =>
      throwsA(isA<UsageError>().having((e) => e.message, 'message', message));

  test('без корня', () {
    expect(
      () => parse(['--ws', '--local-exec']),
      usage('--local-exec needs at least one --workspace-root'),
    );
  });

  test('корень без режима', () {
    expect(
      () => parse(['--stdio', '--workspace-root', temp.path]),
      usage('--workspace-root requires --local-exec'),
    );
  });

  test(
    'пустой путь, отсутствующая папка и файл недопустимы даже вторым корнем',
    () async {
      final file = await File('${temp.path}/file').create();
      for (final path in ['', '${temp.path}/missing', file.path]) {
        expect(
          () => parse([
            '--stdio',
            '--local-exec',
            '--workspace-root',
            temp.path,
            '--workspace-root',
            path,
          ]),
          path.isNotEmpty
              ? usage('--workspace-root $path: not a directory')
              : throwsA(
                  isA<UsageError>().having(
                    (e) => e.message,
                    'message',
                    contains('--workspace-root'),
                  ),
                ),
        );
      }
    },
  );

  test('Windows отклоняет UNC и пути устройств до обращения к диску', () {
    for (final root in [r'\\server\share', r'\\?\C:\work']) {
      final args = parseCommandLine([
        'serve',
        '--stdio',
        '--local-exec',
        '--workspace-root',
        root,
      ]);
      expect(
        () => parseServeResults(
          args,
          environment: {'CODELAB_HOME': r'C:\home'},
          hostPaths: HostPaths.windows,
          workingDirectory: r'C:\work',
        ),
        usage('--workspace-root: UNC and device paths'),
      );
    }
  });

  String core(String path, {bool resolved = false}) => switch (resolved
      ? localHostPaths.toCoreResolved(path)
      : localHostPaths.toCore(path)) {
    Ok(:final value) => value,
    Err() => throw StateError('invalid test path: $path'),
  };

  test(
    'относительный корень от каталога процесса, повторение, запятая в имени',
    () async {
      final second = await Directory('${temp.path}/a,b').create();
      final options = parse([
        '--stdio',
        '--local-exec',
        '--workspace-root',
        '.',
        '--workspace-root',
        second.path,
      ]);
      expect(options.localExec, isTrue);
      expect(options.workspaceRoots.map((root) => root.path), [
        core(Directory.current.path),
        core(second.path),
      ]);
      expect(
        options.workspaceRoots.first.resolved,
        core(await Directory.current.resolveSymbolicLinks(), resolved: true),
      );
    },
  );

  test('ссылка сохраняет и заданный, и раскрытый путь', () async {
    final target = await Directory('${temp.path}/target').create();
    final link = await Link('${temp.path}/alias').create(target.path);
    final root = parse([
      '--ws',
      '--local-exec',
      '--workspace-root',
      link.path,
    ]).workspaceRoots.single;
    expect(root.path, core(link.path));
    expect(
      root.resolved,
      core(await target.resolveSymbolicLinks(), resolved: true),
    );
  }, skip: Platform.isWindows ? 'Создание ссылки требует привилегий' : false);

  ServeOptions ws(String address) => parse([
    '--ws',
    '--local-exec',
    '--workspace-root',
    temp.path,
    '--host',
    address,
  ]);

  for (final address in [
    '0.0.0.0',
    '192.168.1.5',
    '::ffff:127.0.0.1',
    'example.org',
  ]) {
    test('отказ до bind для $address', () {
      expect(
        () => ws(address),
        usage(
          '--local-exec over --ws listens only on a loopback address; '
          'reach it through an SSH tunnel or a TLS reverse proxy',
        ),
      );
    });
  }

  for (final address in ['localhost', '127.0.0.2', '::1']) {
    test('разрешён $address', () {
      expect(ws(address).host, address);
    });
  }

  test('справка называет режим и корень', () {
    expect(serveUsage(), contains('--local-exec'));
    expect(serveUsage(), contains('--workspace-root'));
  });
}
