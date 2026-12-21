@TestOn('windows')
library;

import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

/// Доверие к проекту на настоящих каталогах Windows (spec agent-configuration
/// «Пути хоста в доверии и корне проекта» и «Неподдерживаемый элемент
/// trusted_projects»; design.md change `unify-host-paths`, D6 «Доверие: порядок
/// перевода» и Risks «Доверие начнёт работать», задача 4.1).
///
/// Почему отдельный файл: каталоги и текущий диск процесса есть только на
/// Windows (`@TestOn('windows')`); та же таблица шагов на Linux идёт чистой
/// функцией в `canonical_trusted_entry_test.dart`.
///
/// Красные до 4.2: сегодня `trusted_projects` на Windows не совпадает с
/// каноническим `cwd` (хостовая форма против формы ядра), а строки без корня
/// диска раскрываются от состояния процесса.
void main() {
  late Directory root;
  late String home;
  late String proj;
  late ConfigLoader loader;

  const provider = '''
providers:
  p:
    kind: openai-compatible
    base_url: https://llm.test/v1
    models:
      m: {}
agent:
  default_model: p/m
''';

  const projectMcp = '''
mcp:
  servers:
    - name: files
      type: stdio
      command: files-server
''';

  void write(String path, String text) {
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  // Элемент YAML в одинарных кавычках: `\` в них не escape-символ.
  void trust(String entry) {
    write('$home\\config.yaml', "${provider}trusted_projects: ['$entry']\n");
  }

  ConfigLoadResult load(String cwd) =>
      loader.load(cwd: cwd, environment: {'CODELAB_HOME': home});

  setUp(() {
    final created = Directory.systemTemp.createTempSync('config_trust_win');
    root = Directory(created.resolveSymbolicLinksSync());
    home = '${root.path}\\home';
    proj = '${root.path}\\proj';
    Directory(home).createSync();
    Directory(proj).createSync();
    write('$proj\\.codelab\\config.yaml', projectMcp);
    loader = ConfigLoader();
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('a trusted project on Windows applies the project layer', () {
    trust(proj);

    final result = load(proj);

    expect(result.issues, isEmpty, reason: result.issues.join('\n'));
    final core =
        (HostPaths.windows.toCore(proj) as Ok<String, HostPathError>).value;
    expect(result.config!.trustedProjects, contains(core));
    expect(result.config!.mcpServers.map((s) => s.name), ['files']);
  });

  test('a sibling directory is not trusted', () {
    final evil = '${root.path}\\proj_evil';
    write('$evil\\.codelab\\config.yaml', projectMcp);
    trust(proj);

    final result = load(evil);

    expect(result.issues, isEmpty, reason: result.issues.join('\n'));
    expect(result.config!.mcpServers, isEmpty);
  });

  test(
    'an existing directory relative to the current drive is not trusted',
    () {
      // `\Users\…\proj`: от корня текущего диска процесса. Каталог существует,
      // поэтому раньше раскрывался и становился доверенным.
      final driveRelative = proj.substring(2);
      expect(
        Directory(driveRelative).existsSync(),
        isTrue,
        reason: 'the temporary directory must be on the current drive',
      );
      trust(driveRelative);

      final result = load(proj);

      expect(result.config, isNull);
      final issue = result.issues.single;
      expect(issue.key, 'trusted_projects[0]');
      expect(issue.message, 'expected an absolute path');
    },
  );

  test('a device-prefixed entry of an existing directory is not trusted', () {
    // `\\?\C:\…\proj` Win32 раскрывает в `C:\…\proj`; spec требует отбросить
    // элемент с предупреждением, а конфигурацию оставить валидной.
    trust('\\\\?\\$proj');

    final result = load(proj);

    expect(result.issues, isEmpty, reason: result.issues.join('\n'));
    expect(
      result.warnings.map((w) => w.event),
      contains('config.trusted_projects.unsupported_path'),
    );
    expect(result.config!.mcpServers, isEmpty);
    expect(result.config!.trustedProjects, isEmpty);
  });
}
