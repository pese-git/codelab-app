import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'package_naming_test.dart' show packageName, workspaceMembers;
import 'support/repo_root.dart';

/// Зависимости, которые вправе объявлять ядро агента (PKG-2,
/// `agent-core-architecture` §1.2). `path` добавлен change `unify-host-paths`
/// (D2) и допустим только файлу `host_paths.dart`; расширение набора требует
/// OpenSpec change.
const coreAllowlist = {'http', 'meta', 'collection', 'async', 'crypto', 'path'};

/// Dependencies of the IO package of the agent (agent-core-architecture
/// §1.2).
const ioAllowlist = {
  'codelab_agent_core',
  // Завершение дерева процессов (change `add-client-process-tree-termination`,
  // D10); расширение allowlist агентского пакета — через этот OpenSpec change.
  'codelab_process',
  'path',
  'meta',
  'async',
  'yaml',
  'yaml_edit',
};

/// Dependencies of the ACP server of the agent (agent-core-architecture
/// §1.2).
const acpAllowlist = {
  'codelab_agent_core',
  'codelab_acp_protocol',
  'codelab_acp_transports',
  'meta',
  'async',
};

/// Dependencies of the MCP client of the agent (agent-core-architecture
/// §1.2; design.md change `add-agent-mcp-client`, D14): the core, `http` for
/// streamable HTTP, `meta` and `async`; no `dart:io`, ACP or client packages.
const mcpAllowlist = {'codelab_agent_core', 'http', 'meta', 'async'};

/// Dependencies of the agent binary (workspace-architecture «Автоматический
/// сторож границ пакетов»; design.md change `add-codelab-agent-binary`, D11).
const binaryAllowlist = {
  'codelab_agent_core',
  'codelab_agent_io',
  'codelab_agent_acp',
  'codelab_agent_mcp',
  'codelab_acp_protocol',
  'codelab_acp_transports',
  'args',
  'http',
  'async',
  'meta',
};

/// Dependencies of the client kit (design D2 change
/// `extract-acp-client-kit`): only web-safe packages, so the kit stays free
/// of Flutter and `dart:io` transitively.
const kitAllowlist = {
  'codelab_client_acp',
  'codelab_acp_protocol',
  'codelab_acp_transports',
  'freezed_annotation',
  'meta',
  'collection',
  'async',
  // change `unify-client-host-paths`, D4: явные контексты путей в kit.
  'path',
};

/// Dependencies of the client IO adapters (design D2 change
/// `extract-acp-client-kit`): the kit, the ACP client packages and `path`,
/// no Flutter.
const clientIoAllowlist = {
  'codelab_client_core',
  // Завершение дерева процессов терминала и stdio-агента (change
  // `add-client-process-tree-termination`, D10).
  'codelab_process',
  'codelab_client_acp',
  'codelab_acp_protocol',
  'codelab_acp_transports',
  'path',
  'meta',
};

/// Допустимые зависимости пакета завершения дерева процессов `codelab_process`
/// (workspace-architecture «Автоматический сторож границ пакетов»; design.md
/// change `add-client-process-tree-termination`, D10): только `meta`. Пакет —
/// лист графа без стороны, ни одного пакета `codelab_*` в зависимостях нет.
const processAllowlist = {'meta'};

/// Пакеты, которым разрешено зависеть от `codelab_process` (обратный
/// allowlist, D10).
///
/// Почему отдельно от прямых allowlist: у `codelab_acp_transports`,
/// `codelab_acp_protocol`, `codelab_acp_testing`, `codelab_ui` своего allowlist
/// в сторже нет, и вопрос «кто может» закрывает только это множество. Для
/// приложений, мостов и ядра агента оно дублирует их allowlist.
///
/// Как использовать: [processDependencyViolations] сверяет `dependencies`
/// пакета с этим множеством; тест проходит по всем членам workspace.
const processDependents = {
  'codelab_acp_transports',
  'codelab_client_io',
  'codelab_agent_io',
};

/// `{codelab_process}`, если пакет [name] со `pubspec.yaml` [pubspec] зависит
/// от `codelab_process`, не входя в [processDependents]; иначе пусто.
Set<String> processDependencyViolations(String name, String pubspec) =>
    !processDependents.contains(name) &&
        dependencyKeys(pubspec).contains('codelab_process')
    ? {'codelab_process'}
    : const {};

/// Допустимые зависимости терминального клиента (workspace-architecture
/// «Автоматический сторож границ пакетов»; design.md change `add-codelab-cli`,
/// D3): клиентский слой, ACP-пакеты, тестовый пакет для `test-scenario`,
/// `args`, `dart_tui` для полноэкранного режима и мост `codelab_setup` для
/// `codelab config check` (change `add-agent-configuration`, D14) и мост
/// встроенного агента `codelab_embedded` (change `add-embedded-agent-mode`,
/// D3). Пакетов агента и Flutter здесь нет: к агенту CLI ходит по ACP, а
/// встроенного получает через мост.
const cliAllowlist = {
  'codelab_client_core',
  'codelab_client_io',
  'codelab_client_acp',
  'codelab_acp_protocol',
  'codelab_acp_transports',
  'codelab_acp_testing',
  'codelab_embedded',
  'codelab_setup',
  'dart_tui',
  'args',
  'async',
  'path',
  'meta',
};

/// Допустимые зависимости моста настроек `codelab_setup` (workspace-
/// architecture «Автоматический сторож границ пакетов»; design.md change
/// `add-agent-configuration`, D14): ядро агента, его IO-пакет (используется
/// только в `lib/io.dart`), `http` и `meta`. Мост — единственное место, через
/// которое клиенты (CLI, desktop) достают конфигурацию агента, не импортируя
/// `package:codelab_agent_*` сами. `http` — проверка `/models` мастером и
/// страницей Providers (`HttpProviderCheck`; design.md change
/// `add-provider-setup-ui`, D8, D20); `IOClient` разрешён только `io.dart`.
const setupAllowlist = {
  'codelab_agent_core',
  'codelab_agent_io',
  'http',
  'meta',
};

/// Допустимые зависимости моста встроенного агента `codelab_embedded`
/// (workspace-architecture «Автоматический сторож границ пакетов»; design.md
/// change `add-embedded-agent-mode`, D3): сторона агента целиком (ядро, IO,
/// ACP-сервер, MCP) и ACP-пакеты для пары `InProcessAcpLink`; `codelab_acp_protocol`
/// нужен для `Implementation` в `agentInfo`. Клиентских пакетов и Flutter нет:
/// клиенты зависят от моста, а не он от них.
const embeddedAllowlist = {
  'codelab_agent_core',
  'codelab_agent_io',
  'codelab_agent_acp',
  'codelab_agent_mcp',
  'codelab_acp_protocol',
  'codelab_acp_transports',
  'http',
  'meta',
  'async',
};

/// Допустимые пакеты монорепо в зависимостях desktop-клиента `codelab-app`
/// (workspace-architecture «Автоматический сторож границ пакетов», сценарий
/// «Пакет агента в зависимостях app»; design.md change
/// `add-embedded-agent-mode`, D3).
///
/// Почему: клиенты НЕ ДОЛЖНЫ импортировать `package:codelab_agent_*`; агент
/// приходит в app только через мост `codelab_embedded`. Решения R4-3 и R6-2
/// (design.md, таблица Open Questions): проверяются лишь пакеты `codelab_*`, сторонние зависимости app
/// (`flutter_bloc`, `fluent_ui` и т.п.) не ограничиваются. Настройки агента
/// приходят в app мостом `codelab_setup` (design.md change
/// `add-provider-setup-ui`, D20), `codelab_agent_io` рядом с ним по-прежнему
/// запрещён.
///
/// Как использовать: из `dependencies` `apps/codelab_desktop/pubspec.yaml`
/// берутся ключи с префиксом `codelab_` и сверяются с этим множеством.
const desktopAllowlist = {
  'codelab_client_acp',
  'codelab_client_core',
  'codelab_client_io',
  'codelab_acp_protocol',
  'codelab_acp_transports',
  'codelab_embedded',
  'codelab_setup',
  'codelab_ui',
};

final _section = RegExp(r'^(\w+):\s*(?:#.*)?$');
final _key = RegExp(r'^  ([a-zA-Z0-9_]+):');

/// Keys of the top-level `dependencies:` section of a `pubspec.yaml`.
Set<String> dependencyKeys(String pubspec) {
  final keys = <String>{};
  var inDependencies = false;
  for (final line in pubspec.split('\n')) {
    final section = _section.firstMatch(line);
    if (section != null) {
      inDependencies = section.group(1) == 'dependencies';
      continue;
    }
    final key = _key.firstMatch(line);
    if (inDependencies && key != null) keys.add(key.group(1)!);
  }
  return keys;
}

/// Зависимости `codelab_*` из `dependencies` app, не входящие в
/// [desktopAllowlist].
///
/// Почему: рабочий и негативный тест обязаны проходить через один и тот же
/// код, иначе негативный кейс не доказывает работу сторожа. Сторонние
/// зависимости не проверяются (R6-2, design.md change
/// `add-embedded-agent-mode`, D3).
///
/// Как использовать: передать текст `pubspec.yaml`; пустое множество значит,
/// что нарушений нет, иначе в нём имена лишних пакетов.
Set<String> desktopViolations(String pubspec) => dependencyKeys(
  pubspec,
).where((k) => k.startsWith('codelab_')).toSet().difference(desktopAllowlist);

void main() {
  final root = repoRoot();

  test('codelab_agent_core depends only on the allowlist (PKG-2)', () {
    final pubspec = File(
      p.join(root, 'packages/dart/codelab_agent_core/pubspec.yaml'),
    ).readAsStringSync();

    final extra = dependencyKeys(pubspec).difference(coreAllowlist);

    expect(extra, isEmpty, reason: 'not in allowlist: ${extra.join(', ')}');
  });

  test('codelab_agent_io depends only on its allowlist', () {
    final pubspec = File(
      p.join(root, 'packages/dart/codelab_agent_io/pubspec.yaml'),
    ).readAsStringSync();

    final extra = dependencyKeys(pubspec).difference(ioAllowlist);

    expect(extra, isEmpty, reason: 'not in allowlist: ${extra.join(', ')}');
  });

  test('reports toml in the dependencies of the IO package of the agent', () {
    // `codelab.toml` не читается (design.md change `add-agent-configuration`,
    // D12): зависимость `toml` в allowlist пакета не входит.
    const pubspec = '''
name: codelab_agent_io
dependencies: # allowlist
  codelab_agent_core:
    path: ../codelab_agent_core
  yaml: ^3.1.3
  toml: ^0.16.0
''';

    expect(dependencyKeys(pubspec).difference(ioAllowlist), {'toml'});
  });

  test('codelab_agent_acp depends only on its allowlist', () {
    final pubspec = File(
      p.join(root, 'packages/dart/codelab_agent_acp/pubspec.yaml'),
    ).readAsStringSync();

    final extra = dependencyKeys(pubspec).difference(acpAllowlist);

    expect(extra, isEmpty, reason: 'not in allowlist: ${extra.join(', ')}');
  });

  test('codelab_agent_mcp depends only on its allowlist', () {
    final pubspec = File(
      p.join(root, 'packages/dart/codelab_agent_mcp/pubspec.yaml'),
    ).readAsStringSync();

    final extra = dependencyKeys(pubspec).difference(mcpAllowlist);

    expect(extra, isEmpty, reason: 'not in allowlist: ${extra.join(', ')}');
  });

  test('reports json_rpc_2 in the dependencies of the MCP client', () {
    const pubspec = '''
name: codelab_agent_mcp
dependencies: # allowlist
  codelab_agent_core:
    path: ../codelab_agent_core
  json_rpc_2: ^3.0.0
  http: ^1.5.0
''';

    expect(dependencyKeys(pubspec).difference(mcpAllowlist), {'json_rpc_2'});
  });

  test('apps/codelab_agent depends only on its allowlist', () {
    final pubspec = File(
      p.join(root, 'apps/codelab_agent/pubspec.yaml'),
    ).readAsStringSync();

    final extra = dependencyKeys(pubspec).difference(binaryAllowlist);

    expect(extra, isEmpty, reason: 'not in allowlist: ${extra.join(', ')}');
  });

  test('codelab_client_core depends only on its allowlist', () {
    final pubspec = File(
      p.join(root, 'packages/dart/codelab_client_core/pubspec.yaml'),
    ).readAsStringSync();

    final extra = dependencyKeys(pubspec).difference(kitAllowlist);

    expect(extra, isEmpty, reason: 'not in allowlist: ${extra.join(', ')}');
  });

  // `path` в kit (design.md change `unify-client-host-paths`, D4; spec
  // workspace-architecture «path в зависимостях kit»): разрешён, а соседний
  // чужой пакет остаётся нарушением. Красный, пока `path` нет в kitAllowlist.
  test('the kit allowlist admits path but not codelab_client_io', () {
    const pubspec = '''
name: codelab_client_core
dependencies: # allowlist
  path: ^1.9.0
  codelab_client_io:
    path: ../codelab_client_io
''';

    final extra = dependencyKeys(pubspec).difference(kitAllowlist);

    expect(kitAllowlist, contains('path'));
    expect(extra, {'codelab_client_io'});
  });

  test('codelab_client_io depends only on its allowlist', () {
    final pubspec = File(
      p.join(root, 'packages/dart/codelab_client_io/pubspec.yaml'),
    ).readAsStringSync();

    final extra = dependencyKeys(pubspec).difference(clientIoAllowlist);

    expect(extra, isEmpty, reason: 'not in allowlist: ${extra.join(', ')}');
  });

  test('apps/codelab_cli depends only on its allowlist', () {
    final pubspec = File(
      p.join(root, 'apps/codelab_cli/pubspec.yaml'),
    ).readAsStringSync();

    final extra = dependencyKeys(pubspec).difference(cliAllowlist);

    expect(extra, isEmpty, reason: 'not in allowlist: ${extra.join(', ')}');
  });

  test('codelab_setup depends only on its allowlist', () {
    final pubspec = File(
      p.join(root, 'packages/dart/codelab_setup/pubspec.yaml'),
    ).readAsStringSync();

    final extra = dependencyKeys(pubspec).difference(setupAllowlist);

    expect(extra, isEmpty, reason: 'not in allowlist: ${extra.join(', ')}');
  });

  test('reports dio in the dependencies of the setup bridge', () {
    // `http` теперь разрешён (проверка `/models`, change
    // `add-provider-setup-ui`, D8, D20), поэтому негативный пример — любой
    // другой HTTP-клиент.
    const pubspec = '''
name: codelab_setup
dependencies: # allowlist
  codelab_agent_core:
    path: ../codelab_agent_core
  dio: ^5.0.0
''';

    expect(dependencyKeys(pubspec).difference(setupAllowlist), {'dio'});
  });

  test('the setup bridge may depend on http', () {
    // Сценарий workspace-architecture «http в мосте настроек».
    const pubspec = '''
name: codelab_setup
dependencies: # allowlist
  codelab_agent_core:
    path: ../codelab_agent_core
  codelab_agent_io:
    path: ../codelab_agent_io
  http: ^1.5.0
  meta: ^1.16.0
''';

    expect(setupAllowlist, contains('http'));
    expect(dependencyKeys(pubspec).difference(setupAllowlist), isEmpty);
  });

  test('the terminal client may depend on the embedded agent bridge', () {
    // Мост встроенного агента (design.md change `add-embedded-agent-mode`,
    // D3): клиент получает агента через него, а не через `codelab_agent_*`.
    expect(cliAllowlist, contains('codelab_embedded'));
    expect(cliAllowlist, isNot(contains('codelab_agent_core')));
    expect(cliAllowlist, isNot(contains('codelab_agent_acp')));
  });

  test('the terminal client may depend on the setup bridge', () {
    expect(cliAllowlist, contains('codelab_setup'));
    expect(cliAllowlist, isNot(contains('codelab_agent_io')));
  });

  test('reports a dependency outside the allowlist', () {
    const pubspec = '''
name: codelab_agent_core
dependencies: # allowlist
  http: ^1.2.0
  yaml: ^3.1.3
  meta:
    sdk: flutter
dev_dependencies:
  test: ^1.26.3
''';

    // Пример лишней зависимости — `yaml`, а не `path`: `path` входит в
    // allowlist ядра (change `unify-host-paths`, D2), и тест не должен стать
    // красным по ложной причине. `yaml` ядру запрещает и CFG-5.
    expect(dependencyKeys(pubspec).difference(coreAllowlist), {'yaml'});
  });

  test('the core allowlist contains path (PKG-2, unify-host-paths D2)', () {
    // Сценарий workspace-architecture «path в зависимостях ядра»: `path` нужен
    // модулю `HostPaths` (`lib/src/env/host_paths.dart`).
    expect(coreAllowlist, contains('path'));
  });

  test('codelab_embedded depends only on its allowlist', () {
    final pubspec = File(
      p.join(root, 'packages/dart/codelab_embedded/pubspec.yaml'),
    ).readAsStringSync();

    final extra = dependencyKeys(pubspec).difference(embeddedAllowlist);

    expect(extra, isEmpty, reason: 'not in allowlist: ${extra.join(', ')}');
  });

  test(
    'reports a client package in the dependencies of the embedded agent',
    () {
      // Клиенты зависят от моста, обратная зависимость создала бы цикл
      // (design.md change `add-embedded-agent-mode`, D3).
      const pubspec = '''
name: codelab_embedded
dependencies: # allowlist
  codelab_agent_core:
    path: ../codelab_agent_core
  codelab_agent_acp:
    path: ../codelab_agent_acp
  codelab_client_core:
    path: ../codelab_client_core
''';

      expect(dependencyKeys(pubspec).difference(embeddedAllowlist), {
        'codelab_client_core',
      });
    },
  );

  test('apps/codelab_desktop depends only on allowed codelab_* packages', () {
    final pubspec = File(
      p.join(root, 'apps/codelab_desktop/pubspec.yaml'),
    ).readAsStringSync();

    final extra = desktopViolations(pubspec);

    expect(extra, isEmpty, reason: 'not in allowlist: ${extra.join(', ')}');
  });

  test('reports an agent package in the dependencies of the desktop app', () {
    // Пакет агента в `dependencies` app (workspace-architecture, сценарий
    // «Пакет агента в зависимостях app»): агент приходит только через мост.
    const pubspec = '''
name: codelab_desktop
dependencies: # allowlist
  flutter_bloc: ^9.0.0
  codelab_embedded:
    path: ../../packages/dart/codelab_embedded
  codelab_agent_core:
    path: ../../packages/dart/codelab_agent_core
''';

    final extra = desktopViolations(pubspec);

    expect(extra, {'codelab_agent_core'});
  });

  test('the desktop app may depend on the settings bridge, not on the agent '
      'IO package', () {
    // workspace-architecture, сценарий «Мост настроек в зависимостях app»
    // (design.md change `add-provider-setup-ui`, D20): `codelab_setup` и
    // `codelab_embedded` — разрешённые мосты, `codelab_agent_io` рядом с ними
    // по-прежнему нарушение.
    const bridges = '''
name: codelab_desktop
dependencies: # allowlist
  codelab_embedded:
    path: ../../packages/dart/codelab_embedded
  codelab_setup:
    path: ../../packages/dart/codelab_setup
''';
    const withAgentIo = '''
name: codelab_desktop
dependencies: # allowlist
  codelab_setup:
    path: ../../packages/dart/codelab_setup
  codelab_agent_io:
    path: ../../packages/dart/codelab_agent_io
''';

    expect(desktopViolations(bridges), isEmpty);
    expect(desktopViolations(withAgentIo), {'codelab_agent_io'});
    expect(desktopAllowlist, contains('codelab_setup'));
  });

  test('the desktop app depends on the settings bridge in pubspec.yaml', () {
    final pubspec = File(
      p.join(root, 'apps/codelab_desktop/pubspec.yaml'),
    ).readAsStringSync();

    expect(dependencyKeys(pubspec), contains('codelab_setup'));
  });

  test('codelab_process depends only on its allowlist (D10)', () {
    final pubspec = File(
      p.join(root, 'packages/dart/codelab_process/pubspec.yaml'),
    ).readAsStringSync();

    final extra = dependencyKeys(pubspec).difference(processAllowlist);

    expect(extra, isEmpty, reason: 'not in allowlist: ${extra.join(', ')}');
  });

  test('reports a monorepo package in the dependencies of codelab_process', () {
    const pubspec = '''
name: codelab_process
dependencies: # allowlist
  meta: ^1.16.0
  codelab_client_acp:
    path: ../codelab_client_acp
''';

    expect(dependencyKeys(pubspec).difference(processAllowlist), {
      'codelab_client_acp',
    });
  });

  test('the IO adapters may depend on codelab_process (D10)', () {
    expect(clientIoAllowlist, contains('codelab_process'));
    expect(ioAllowlist, contains('codelab_process'));
  });

  test('only the allowed packages depend on codelab_process (D10)', () {
    final offenders = <String>[];
    for (final member in workspaceMembers(root)) {
      final pubspec = File(
        p.join(root, member, 'pubspec.yaml'),
      ).readAsStringSync();
      final name = packageName(root, member);
      if (processDependencyViolations(name, pubspec).isNotEmpty) {
        offenders.add(name);
      }
    }

    expect(offenders, isEmpty, reason: offenders.join(', '));
  });

  test('reports codelab_process outside the reverse allowlist', () {
    const dependent = '''
dependencies: # allowlist
  codelab_process:
    path: ../codelab_process
''';

    expect(processDependencyViolations('codelab_desktop', dependent), {
      'codelab_process',
    });
    expect(processDependencyViolations('codelab_client_core', dependent), {
      'codelab_process',
    });
    for (final allowed in processDependents) {
      expect(processDependencyViolations(allowed, dependent), isEmpty);
    }
  });
}
