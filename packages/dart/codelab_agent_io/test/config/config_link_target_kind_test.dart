// Вид цели символической ссылки по стилю хоста (design.md change
// `unify-host-paths`, D6): чистая функция, проверяется на любой ОС
// швом `HostPaths`.
import 'package:codelab_agent_core/codelab_agent_core.dart' show HostPaths;
import 'package:codelab_agent_io/src/config/config_link_containment.dart'
    show LinkTargetKind, linkTargetKind;
import 'package:test/test.dart';

void main() {
  group('linkTargetKind: Windows', () {
    const windows = HostPaths.windows;
    for (final target in [
      r'\server\share\x',
      r'UNC\x',
      'unc/x',
      r'\?\C:\x',
      r'C:\a\nul',
      r'Volume{abc}\x',
      '/foo',
      r'\foo',
      'C:foo',
    ]) {
      test('$target — unsupported (fail-closed)', () {
        expect(linkTargetKind(target, windows), LinkTargetKind.unsupported);
      });
    }
    for (final target in [r'C:\x', 'C:/x']) {
      test('$target — absolute', () {
        expect(linkTargetKind(target, windows), LinkTargetKind.absolute);
      });
    }
    for (final target in ['rel', r'a\b', '../x']) {
      test('$target — relative', () {
        expect(linkTargetKind(target, windows), LinkTargetKind.relative);
      });
    }
  });

  group('linkTargetKind: POSIX', () {
    const posix = HostPaths.posix;
    test('UNC/x — относительная: имя каталога', () {
      expect(linkTargetKind('UNC/x', posix), LinkTargetKind.relative);
    });
    test('/x — absolute', () {
      expect(linkTargetKind('/x', posix), LinkTargetKind.absolute);
    });
    test('rel — relative', () {
      expect(linkTargetKind('rel', posix), LinkTargetKind.relative);
    });
    test(r'C:\x — относительная: `\` и `C:` — часть имени', () {
      expect(linkTargetKind(r'C:\x', posix), LinkTargetKind.relative);
    });
  });
}
