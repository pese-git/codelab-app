import 'package:codelab_agent_core/codelab_agent_core.dart' show HostPaths;
import 'package:codelab_agent_io/codelab_agent_io.dart'
    show workingDirectoryProblem;
import 'package:test/test.dart';

/// Тексты причин отказа рабочего каталога хоста (spec agent-binary «Рабочий
/// каталог бинаря вне модели путей»; design.md change `unify-host-paths`, D6
/// «Тексты причин отказа»).
///
/// Почему здесь, а не в приложении: `workingDirectoryProblem` живёт в
/// `codelab_agent_io`, и табличный тест чистой функции принадлежит пакету;
/// процессные кейсы `runCodelabAgent` остались в `apps/codelab_agent`. Стиль —
/// шов: `HostPaths.windows` проверяет ветку Windows на любой ОС.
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
        workingDirectoryProblem(r'\\server\share\proj', HostPaths.windows),
        '$unsupported: UNC and device paths',
      );
      expect(
        workingDirectoryProblem(r'\\?\C:\proj', HostPaths.windows),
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
        r'\\secret-server\share\proj',
        HostPaths.windows,
      );

      expect(problem, isNot(contains('secret-server')));
    });

    test('a POSIX absolute path passes', () {
      expect(workingDirectoryProblem('/work/proj', HostPaths.posix), isNull);
    });
  });
}
