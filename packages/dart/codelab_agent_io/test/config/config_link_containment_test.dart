@TestOn('windows')
library;

import 'dart:io';

import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

/// Цель символической ссылки проектного слоя на настоящем Windows (spec
/// agent-configuration «Абсолютный путь файла конфигурации по стилю хоста»,
/// сценарий «Ссылка проектного слоя на UNC»; design.md change
/// `unify-host-paths`, D6 «Пути хоста, которые остаются вне `HostPaths`»,
/// задача 4.7).
///
/// Почему отдельный файл: символические ссылки нужны настоящие, а они
/// создаются только на Windows (`@TestOn('windows')`, режим разработчика или
/// права на ссылки). Поведение цели POSIX (`/…` — абсолютная, относительная —
/// относительная) проверяют тесты `config_loader_link_containment_test.dart`
/// на Linux.
///
/// Красный до 4.8: сегодня цель `\\server\share\config.yaml` считается
/// относительной и приклеивается к пройденному пути, а не отклоняется.
void main() {
  late Directory root;
  late String home;
  late String cwd;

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

  setUp(() {
    final created = Directory.systemTemp.createTempSync('config_link_unc');
    root = Directory(created.resolveSymbolicLinksSync());
    home = '${root.path}\\home';
    cwd = '${root.path}\\proj';
    Directory(home).createSync();
    Directory('$cwd\\.codelab').createSync(recursive: true);
    File('$home\\config.yaml').writeAsStringSync(provider);
  });

  tearDown(() => root.deleteSync(recursive: true));

  test(r'Ссылка проектного слоя на UNC: the layer is refused with a problem '
      'without the target', () {
    Link(
      '$cwd\\.codelab\\config.yaml',
    ).createSync(r'\\server\share\config.yaml');

    final result = ConfigLoader().load(
      cwd: cwd,
      environment: {'CODELAB_HOME': home},
    );

    expect(result.issues, hasLength(1), reason: result.issues.join('\n'));
    final issue = result.issues.single;
    expect(issue.source, endsWith('.codelab/config.yaml'));
    expect(issue.message, contains('unsupported symbolic link target'));
    expect('${issue.source} ${issue.message}', isNot(contains('server')));
    expect(result.config, isNull);
  });
}
