import 'dart:io';

import 'package:codelab_agent/codelab_agent.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart' show HostPaths;
import 'package:codelab_agent_io/codelab_agent_io.dart'
    show workingDirectoryProblem;
import 'package:test/test.dart';

/// Рабочий каталог бинаря вне модели путей (spec agent-binary «Рабочий
/// каталог бинаря вне модели путей»; design.md change `unify-host-paths`,
/// D6 «Рабочий каталог хоста», D7; задача 3.5).
///
/// Почему: запуск из UNC-каталога (`\server\share\proj`) или каталога с
/// недопустимым сегментом уронил бы процесс `ArgumentError` конструктора
/// `LocalExecutionEnv` без диагностики. Хост проверяет каталог сам, до
/// загрузки конфига. Стиль и каталог — швы теста: на Linux `HostPaths.windows`
/// и строка `\server\share\proj` проверяют ветку Windows без Windows.
void main() {
  const unsupported = 'the working directory is not supported';

  group('workingDirectoryProblem: one text for the binary, the embedded '
      'agent and -32602', () {
    test(r'UNC and device paths: C:\work\proj passes, UNC is refused', () {
      expect(
        workingDirectoryProblem(r'C:\work\proj', HostPaths.windows),
        isNull,
      );
      expect(
        workingDirectoryProblem(r'\server\share\proj', HostPaths.windows),
        '$unsupported: UNC and device paths',
      );
      expect(
        workingDirectoryProblem(r'\?\C:\proj', HostPaths.windows),
        '$unsupported: UNC and device paths',
      );
    });

    test('an invalid segment', () {
      expect(
        workingDirectoryProblem(r'C:\proj\nul', HostPaths.windows),
        '$unsupported: invalid Windows path segment',
      );
    });

    test('anything else is "not an absolute path"', () {
      for (final path in [r'proj', r'C:proj', r'\proj', '']) {
        expect(
          workingDirectoryProblem(path, HostPaths.windows),
          '$unsupported: not an absolute path',
          reason: path,
        );
      }
      expect(
        workingDirectoryProblem('proj', HostPaths.posix),
        '$unsupported: not an absolute path',
      );
    });

    test('the text never contains the path', () {
      final problem = workingDirectoryProblem(
        r'\secret-server\share\proj',
        HostPaths.windows,
      );

      expect(problem, isNot(contains('secret-server')));
    });

    test('a POSIX absolute path passes', () {
      expect(workingDirectoryProblem('/work/proj', HostPaths.posix), isNull);
    });
  });

  group('runCodelabAgent serve checks the directory before the config', () {
    late Directory temp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('codelab_agent_wd_');
    });

    tearDown(() => temp.deleteSync(recursive: true));

    /// Запуск в процессе теста с перехватом stderr. Каталог и стиль идут
    /// швом `runCodelabAgent(workingDirectory:, hostPaths:)`.
    Future<(int, String)> run(String directory, HostPaths hostPaths) async {
      // Битый конфиг: если бы `ConfigLoader` вызвали, в stderr появились бы
      // его проблемы, и точное равенство ниже не выполнилось бы.
      final home = Directory('${temp.path}/home')..createSync();
      File('${home.path}/config.yaml').writeAsStringSync('budget: [\n');
      final err = StringBuffer();
      final code = await IOOverrides.runZoned(
        () => runCodelabAgent(
          ['serve', '--stdio'],
          environment: {'CODELAB_HOME': home.path},
          workingDirectory: directory,
          hostPaths: hostPaths,
        ),
        stderr: () => _CapturingStdout(err),
      );
      return (code, err.toString());
    }

    test(r'\server\share\proj: code 64, one line without the path, '
        'ConfigLoader is not called', () async {
      final (code, err) = await run(r'\server\share\proj', HostPaths.windows);

      expect(code, 64);
      expect(
        err,
        'codelab-agent: the working directory is not supported: '
        'UNC and device paths\n',
      );
    });

    test(r'C:\work\proj passes the check: the config is loaded next (the '
        'broken config is reported, not the directory)', () async {
      final (code, err) = await run(r'C:\work\proj', HostPaths.windows);

      expect(code, 64);
      expect(err, isNot(contains(unsupported)));
      expect(err, isNot(contains(r'C:\work\proj')));
      expect(err, contains('config.yaml'));
    });
  });
}

final class _CapturingStdout implements Stdout {
  _CapturingStdout(this.sink);

  final StringBuffer sink;

  @override
  void write(Object? object) => sink.write(object);

  @override
  void writeln([Object? object = '']) => sink.writeln(object);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
