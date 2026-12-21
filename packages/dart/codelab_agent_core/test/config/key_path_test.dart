import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/config/key_path.dart'
    show isAbsolutePath;
import 'package:test/test.dart';

import 'config_support.dart';

/// Пути в конфигурации — пути ядра (change `unify-host-paths`, D6, задача
/// 4.5): абсолютный путь начинается с `/`, разделитель один — `/`. Формы
/// Windows (`\work`, `C:work`, `C:\proj`) хост переводит в путь ядра до
/// ядра (`HostPaths`), поэтому ядро их абсолютными не считает.
void main() {
  group('isAbsolutePath: путь ядра', () {
    test('/work и /c/proj абсолютны', () {
      expect(isAbsolutePath('/work'), isTrue);
      expect(isAbsolutePath('/c/proj'), isTrue);
    });

    for (final path in [r'\work', 'C:work', r'C:\proj']) {
      test('$path не абсолютен', () {
        expect(isAbsolutePath(path), isFalse);
      });
    }
  });

  group('samePath: разделитель только /', () {
    test(r'обратная косая черта не разделитель: /x/a\b != /x/a/b', () {
      expect(samePath(r'/x/a\b', '/x/a/b'), isFalse);
    });

    test('замыкающий / не различает пути', () {
      expect(samePath('/c/proj', '/c/proj/'), isTrue);
    });
  });

  test('trusted_projects: C:work в слое user — expected an absolute path', () {
    final result = load([
      layer(baseValues()),
      layer({
        ...baseValues(),
        'trusted_projects': ['C:work'],
      }),
    ], projectRoot: '/proj');

    final problem = result.issues.singleWhere(
      (issue) => issue.key == 'trusted_projects[0]',
      orElse: () => fail('нет проблемы trusted_projects[0]: ${result.issues}'),
    );
    expect(problem.message, 'expected an absolute path');
  });
}
