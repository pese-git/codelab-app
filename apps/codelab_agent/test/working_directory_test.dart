import 'dart:io';

import 'package:codelab_agent/codelab_agent.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart' show HostPaths;
import 'package:test/test.dart';

/// Рабочий каталог бинаря вне модели путей (spec agent-binary «Рабочий
/// каталог бинаря вне модели путей»; design.md change `unify-host-paths`,
/// D6 «Рабочий каталог хоста», D7; задача 3.5).
///
/// Почему: запуск из UNC-каталога (`\\server\share\proj`) или каталога с
/// недопустимым сегментом уронил бы процесс `ArgumentError` конструктора
/// `LocalExecutionEnv` без диагностики. Хост проверяет каталог сам, до
/// загрузки конфига. Стиль и каталог — швы теста: на Linux `HostPaths.windows`
/// и строка `\\server\share\proj` проверяют ветку Windows без Windows.
void main() {
  const unsupported = 'the working directory is not supported';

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

    test(r'\\server\share\proj: code 64, one line without the path, '
        'ConfigLoader is not called', () async {
      final (code, err) = await run(r'\\server\share\proj', HostPaths.windows);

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
