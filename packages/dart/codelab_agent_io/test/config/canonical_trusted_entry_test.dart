import 'package:codelab_agent_core/codelab_agent_core.dart' show HostPaths;
import 'package:codelab_agent_io/src/config/canonical_trusted_entry.dart';
import 'package:test/test.dart';

/// Порядок шагов доверия (design.md change `unify-host-paths`, D6 «Доверие:
/// порядок перевода»; spec agent-configuration «Неподдерживаемый элемент
/// trusted_projects», задача 4.1).
///
/// Почему таблицей на чистой функции: безопасность держится на порядке «`toCore`
/// до диска» — существующий каталог по строке, которая абсолютным путём не
/// является (`C:work`, `\work`, POSIX-`proj`), не должен раскрываться от
/// состояния процесса. Фейковый `resolve` записывает вызовы, поэтому «диск не
/// тронут» проверяется на Linux с `HostPaths.windows`.
void main() {
  const notAbsolute = 'expected an absolute path';
  const uncText = 'ignored: UNC and device paths are not supported';
  const segmentText = 'ignored: invalid Windows path segment';

  // `answers` — что вернёт шов по строке хоста; нет ключа — «не существует».
  ({CanonicalTrustedEntry result, List<String> calls}) run(
    String entry, {
    required HostPaths hostPaths,
    String? home,
    Map<String, String> answers = const {},
  }) {
    final calls = <String>[];
    final result = canonicalTrustedEntry(
      entry,
      home: home,
      hostPaths: hostPaths,
      resolve: (hostPath) {
        calls.add(hostPath);
        return answers[hostPath];
      },
    );
    return (result: result, calls: calls);
  }

  group('HostPaths.windows', () {
    for (final entry in [r'C:work', r'\work', '']) {
      test('"$entry" is a problem and the disk is not touched', () {
        final out = run(entry, hostPaths: HostPaths.windows);

        expect(out.result, isA<TrustedEntryProblem>());
        expect((out.result as TrustedEntryProblem).message, notAbsolute);
        expect(out.calls, isEmpty);
      });
    }

    for (final (entry, text) in [
      (r'\\server\share\proj', uncText),
      (r'\\?\C:\proj', uncText),
      (r'C:\proj\nul', segmentText),
    ]) {
      test(
        '"$entry" is dropped with a warning and the disk is not touched',
        () {
          final out = run(entry, hostPaths: HostPaths.windows);

          expect(out.result, isA<TrustedEntryUnsupported>());
          expect((out.result as TrustedEntryUnsupported).message, text);
          expect(out.calls, isEmpty);
        },
      );
    }

    test('an existing directory becomes the core path of resolve result', () {
      final out = run(
        r'C:\work\proj',
        hostPaths: HostPaths.windows,
        answers: {r'C:\work\proj': r'C:\work\proj'},
      );

      expect(out.calls, [r'C:\work\proj']);
      expect(out.result, isA<TrustedEntryPath>());
      expect((out.result as TrustedEntryPath).path, '/c/work/proj');
    });

    test('resolve to a UNC target is dropped with a warning (fail-closed)', () {
      final out = run(
        r'C:\proj',
        hostPaths: HostPaths.windows,
        answers: {r'C:\proj': r'\\server\share\proj'},
      );

      expect(out.calls, [r'C:\proj']);
      expect(out.result, isA<TrustedEntryUnsupported>());
      expect((out.result as TrustedEntryUnsupported).message, uncText);
    });

    test('a directory that does not exist stays the lexical core path', () {
      final out = run(r'C:\proj', hostPaths: HostPaths.windows);

      expect(out.calls, [r'C:\proj']);
      expect(out.result, isA<TrustedEntryPath>());
      expect((out.result as TrustedEntryPath).path, '/c/proj');
    });

    test('~/proj expands to home before the translation', () {
      final out = run(
        '~/proj',
        home: r'C:\Users\x',
        hostPaths: HostPaths.windows,
      );

      expect(out.result, isA<TrustedEntryPath>());
      expect((out.result as TrustedEntryPath).path, '/c/Users/x/proj');
    });
  });

  group('HostPaths.posix', () {
    test('a relative entry is a problem and the disk is not touched', () {
      final out = run('proj', hostPaths: HostPaths.posix);

      expect(out.result, isA<TrustedEntryProblem>());
      expect((out.result as TrustedEntryProblem).message, notAbsolute);
      expect(out.calls, isEmpty);
    });

    test('an absolute entry is the resolve result', () {
      final out = run(
        '/work/proj',
        hostPaths: HostPaths.posix,
        answers: {'/work/proj': '/real/proj'},
      );

      expect(out.calls, ['/work/proj']);
      expect(out.result, isA<TrustedEntryPath>());
      expect((out.result as TrustedEntryPath).path, '/real/proj');
    });
  });
}
