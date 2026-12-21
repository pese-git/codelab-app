import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

/// Предикаты элемента `skills.extra_roots` (design.md change
/// `add-app-skills-page`, D5, ревью итерации 2: один предикат для загрузчика
/// и моста; change `unify-host-paths`, D6 «Вид корня навыков», задача 4.10а).
///
/// Почему в ядре: загрузчик (`codelab_agent_io`) и мост настроек
/// (`codelab_setup`, web-безопасный) решают по одному признаку, читать ли
/// относительный корень у недоверенного проекта; два дубликата разошлись бы.
/// Чистые функции над строкой, без `dart:io`. Вид элемента определяет
/// `HostPaths` вызывающего (стиль ядро не выбирает), поэтому все тесты идут на
/// любой ОС с явным стилем.
void main() {
  // Spec agent-configuration, сценарий «Виды элемента по стилю»: элемент,
  // абсолютен ли он, относителен ли.
  group('виды элемента по стилю хоста', () {
    const windows = <(String, bool, bool)>[
      (r'C:\skills', true, false),
      ('C:/skills', true, false),
      (r'\\server\share\s', true, false),
      (r'\work', true, false),
      ('/opt/s', true, false),
      ('.claude/skills', false, true),
      ('~/s', false, false),
      ('~', false, false),
      ('~bob/skills', false, false),
      ('https://x/skills', false, false),
    ];
    const posix = <(String, bool, bool)>[
      ('/opt/s', true, false),
      (r'C:\skills', false, true),
      ('C:/skills', false, true),
      ('.claude/skills', false, true),
      ('skills', false, true),
      ('../other/skills', false, true),
      ('~/s', false, false),
      ('~', false, false),
      ('~bob/skills', false, false),
      ('https://x/skills', false, false),
    ];

    for (final (raw, absolute, relative) in windows) {
      test('windows: $raw — абсолютный $absolute, относительный $relative', () {
        expect(isAbsoluteSkillRoot(raw, HostPaths.windows), absolute);
        expect(isRelativeSkillRoot(raw, HostPaths.windows), relative);
      });
    }
    for (final (raw, absolute, relative) in posix) {
      test('posix: $raw — абсолютный $absolute, относительный $relative', () {
        expect(isAbsoluteSkillRoot(raw, HostPaths.posix), absolute);
        expect(isRelativeSkillRoot(raw, HostPaths.posix), relative);
      });
    }
  });

  test('isHomeSkillRoot: только ~ и ~/…', () {
    expect(isHomeSkillRoot('~'), isTrue);
    expect(isHomeSkillRoot('~/skills'), isTrue);
    expect(isHomeSkillRoot('~bob/skills'), isFalse);
    expect(isHomeSkillRoot('/x'), isFalse);
  });
}
