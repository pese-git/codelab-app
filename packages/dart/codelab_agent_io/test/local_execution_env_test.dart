import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

import '../../codelab_agent_core/test/env/execution_env_contract.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('local_env_');
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  executionEnvContract(
    'LocalExecutionEnv',
    create: () async => LocalExecutionEnv(
      cwd: Directory.systemTemp
          .createTempSync('local_contract_')
          .resolveSymbolicLinksSync(),
    ),
    writeBytes: (env, path, bytes) async {
      File(path)
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
    },
  );

  test('implements every optional capability', () {
    final env = LocalExecutionEnv(cwd: tmp.path);

    expect(env, isA<DirectoryListing>());
    expect(env, isA<BinaryFiles>());
    expect(env, isA<PathResolver>());
  });

  // Заменяет тест из `ebe11690` («`stat` и `realpath` принимают путь хоста
  // Windows с диском как абсолютный»): сервер ACP теперь переводит `cwd` в
  // путь ядра сам (`HostPaths.toCore`, раздел 2), а методы окружения
  // принимают только пути ядра (spec agent-execution-env «Путь хоста в методе
  // окружения не принимается»; design.md change `unify-host-paths`, D6).
  // Группа идёт на любой ОС: до диска дело не доходит.
  group('host paths in env methods (D6)', () {
    const windows = HostPaths.windows;

    /// Всё, к чему код под тестом обратился на диске: `File`, `Directory`,
    /// `Link`, `stat`. Перехват бросает ошибку, поэтому обращение видно и в
    /// списке, и в результате. Запуск процесса `IOOverrides` не перехватывает:
    /// «без процесса» подтверждается результатом `Err(spawnFailed)` (на Linux
    /// настоящий `echo` дал бы `Ok`).
    Future<(T, List<String>)> withoutDisk<T>(Future<T> Function() body) async {
      final touched = <String>[];
      Never deny(String what, String path) {
        touched.add('$what($path)');
        throw StateError('disk access: $what($path)');
      }

      final result = await IOOverrides.runZoned(
        body,
        createFile: (path) => deny('File', path),
        createDirectory: (path) => deny('Directory', path),
        createLink: (path) => deny('Link', path),
        stat: (path) => deny('stat', path),
        statSync: (path) => deny('statSync', path),
        fseGetType: (path, followLinks) => deny('type', path),
        fseGetTypeSync: (path, followLinks) => deny('typeSync', path),
      );
      return (result, touched);
    }

    Matcher unsupported() => isA<Err<Object?, FileError>>().having(
      (e) => e.error.code,
      'code',
      FileErrorCode.unsupported,
    );

    LocalExecutionEnv env([String cwd = '/c/proj']) =>
        LocalExecutionEnv(cwd: cwd, hostPaths: windows);

    test('stat of a host path with a drive is unsupported, no disk access '
        '(scenario "Путь хоста в методе окружения не принимается")', () async {
      // Путь считается относительным: `/c/proj/C:\proj` — один сегмент с `:`
      // и `\`, его `toHost` отклоняет.
      final (result, touched) = await withoutDisk(() => env().stat(r'C:\proj'));

      expect(result, unsupported());
      expect(touched, isEmpty);
    });

    test('realpath of a host path with a drive is unsupported too', () async {
      final (result, touched) = await withoutDisk(
        () => env().realpath(r'C:\proj'),
      );

      expect(result, unsupported());
      expect(touched, isEmpty);
    });

    group(
      'a segment Win32 reads differently from the core '
      '(scenario "Сегмент с обратной косой чертой не выходит за корень")',
      () {
        for (final path in [
          r'/c/proj/a\..\..\x',
          '/c/proj/x.',
          '/c/proj/f:s',
          '/c/proj/nul.txt',
        ]) {
          test('writeText $path', () async {
            final (result, touched) = await withoutDisk(
              () => env().writeText(path, 'data'),
            );

            expect(result, unsupported());
            expect(touched, isEmpty);
          });
        }
      },
    );

    group('PERM-11 bypass through a Windows segment creates no file '
        '(scenario "Обход PERM-11 через сегмент Windows не создаёт файл")', () {
      // Сравнение PERM-11 режет путь по `/`: оба пути для него — не
      // защищённый `/c/proj/.codelab/config.local.yaml`, а Win32 прочёл бы их
      // именно им.
      for (final path in [
        r'/c/proj/.codelab\config.local.yaml',
        '/c/proj/.codelab/config.local.yaml.',
      ]) {
        test('writeText $path', () async {
          final (result, touched) = await withoutDisk(
            () => env().writeText(path, 'x: 1'),
          );

          expect(result, unsupported());
          expect(touched, isEmpty);
        });
      }
    });

    group('a core path that is not representable '
        '(scenario "Непредставимый путь ядра")', () {
      test('readText /server/share/a.txt', () async {
        final (result, touched) = await withoutDisk(
          () => env().readText('/server/share/a.txt'),
        );

        expect(result, unsupported());
        expect(touched, isEmpty);
      });

      test('exec with cwd / is spawnFailed without a process', () async {
        final (result, touched) = await withoutDisk(
          () => env().exec('echo hi', ExecOptions(cwd: '/')),
        );

        expect(
          result,
          isA<Err<ExecResult, ExecError>>().having(
            (e) => e.error.code,
            'code',
            ExecErrorCode.spawnFailed,
          ),
        );
        expect(touched, isEmpty);
      });
    });

    group('the constructor takes both forms of cwd '
        '(scenario "Конструктор принимает обе формы cwd")', () {
      for (final (given, core) in [
        (r'C:\proj', '/c/proj'),
        ('/c/proj', '/c/proj'),
        ('/', '/'),
      ]) {
        test('$given -> $core, no disk access', () async {
          final (cwd, touched) = await withoutDisk(() async => env(given).cwd);

          expect(cwd, core);
          expect(touched, isEmpty);
        });
      }

      test('a drive-relative cwd is an ArgumentError with the reason', () {
        // Ошибка программиста: хост проверяет каталог до создания окружения
        // (D6 «Рабочий каталог хоста»).
        expect(
          () => env('C:proj'),
          throwsA(
            isA<ArgumentError>().having(
              (e) => '$e',
              'message',
              contains('driveRelative'),
            ),
          ),
        );
      });
    });

    test('hostPaths is a read-only field returning the given variant', () {
      expect(env().hostPaths, same(HostPaths.windows));
      expect(
        LocalExecutionEnv(cwd: '/', hostPaths: HostPaths.posix).hostPaths,
        same(HostPaths.posix),
      );
    });

    test('hostPaths defaults to localHostPaths', () {
      expect(LocalExecutionEnv(cwd: '/').hostPaths, same(localHostPaths));
    });
  });

  test('a BOM at the start of a file is kept by readText', () async {
    final root = tmp.resolveSymbolicLinksSync();
    File('$root/b.txt').writeAsBytesSync([0xEF, 0xBB, 0xBF, 0x61]);
    final env = LocalExecutionEnv(cwd: root);

    expect(await env.readText('b.txt'), const Ok<String, FileError>('\uFEFFa'));
  });

  group('BoundedEnv over real links', () {
    late String root;
    late String outside;

    setUp(() {
      final base = tmp.resolveSymbolicLinksSync();
      root = '$base/proj';
      outside = '$base/proj_evil';
      Directory('$root/site/docs').createSync(recursive: true);
      Directory(outside).createSync();
      File('$outside/secret').writeAsStringSync('token');
      Link('$root/link').createSync(outside);
      Link('$root/docs').createSync('$root/site/docs');
    });

    test('a sibling directory with a shared prefix is outside', () async {
      final env = await BoundedEnv.wrap(LocalExecutionEnv(cwd: root), root);

      final result = await env.readText('$outside/secret');

      expect(
        result,
        isA<Err<String, FileError>>().having(
          (e) => e.error.code,
          'code',
          FileErrorCode.outsideWorkspace,
        ),
      );
    });

    test('a link out of the root is outside', () async {
      final env = await BoundedEnv.wrap(LocalExecutionEnv(cwd: root), root);

      final result = await env.readText('link/secret');

      expect(
        result,
        isA<Err<String, FileError>>().having(
          (e) => e.error.code,
          'code',
          FileErrorCode.outsideWorkspace,
        ),
      );
    });

    test('a new file behind a link into the root is written', () async {
      final env = await BoundedEnv.wrap(LocalExecutionEnv(cwd: root), root);

      final result = await env.writeText('docs/new/file.md', 'new');

      expect(result, isA<Ok<void, FileError>>());
      expect(File('$root/site/docs/new/file.md').readAsStringSync(), 'new');
    });

    test('listDir shows a link as a link', () async {
      final env = LocalExecutionEnv(cwd: root);

      final listing = await env.listDir(root);

      expect(
        listing,
        isA<Ok<List<FileStat>, FileError>>().having(
          (r) => {for (final s in r.value) s.path.split('/').last: s.type},
          'entries',
          {
            'docs': FileType.link,
            'link': FileType.link,
            'site': FileType.directory,
          },
        ),
      );
    });
  });
}
