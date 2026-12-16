import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/import_scanner.dart';
import 'support/repo_root.dart';
import 'support/rules.dart';

void main() {
  final root = repoRoot();

  for (final rule in rules) {
    test('${rule.dir}: no forbidden imports in lib/', () {
      expect(
        Directory(p.join(root, rule.dir)).existsSync(),
        isTrue,
        reason: '${rule.dir} is listed in rules.dart but does not exist',
      );
      final violations = scan(root, rule);
      expect(violations, isEmpty, reason: violations.join('\n'));
    });
  }

  test('reports dart:io imported by a core library', () {
    final tmp = Directory.systemTemp.createTempSync('guard_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'src', 'x.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync("import 'a.dart' if (dart.library.io) 'dart:io';\n");

    final violations = scan(tmp.path, PackageRule('.', forbidden: webUnsafe));

    expect(violations.single, endsWith('lib/src/x.dart:1 -> dart:io'));
  });

  // CFG-5: разборщики конфигурации живут только в codelab_agent_io; ядро
  // получает уже разобранные деревья (change `add-agent-configuration`, D1).
  test('reports a configuration parser imported by the agent core', () {
    final tmp = Directory.systemTemp.createTempSync('guard_cfg_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'src', 'config', 'reader.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync("import 'package:yaml/yaml.dart';\n");
    final rule = rules.firstWhere(
      (r) => r.dir == 'packages/dart/codelab_agent_core',
    );

    final violations = scan(
      tmp.path,
      PackageRule('.', forbidden: rule.forbidden),
    );

    expect(
      violations.single,
      endsWith('lib/src/config/reader.dart:1 -> package:yaml/yaml.dart'),
    );
  });

  test('reports ACP imported by the IO package of the agent', () {
    final tmp = Directory.systemTemp.createTempSync('guard_io_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'src', 'env.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';\n",
      );
    final rule = rules.firstWhere(
      (r) => r.dir == 'packages/dart/codelab_agent_io',
    );

    final violations = scan(
      tmp.path,
      PackageRule('.', forbidden: rule.forbidden),
    );

    expect(
      violations.single,
      endsWith(
        'lib/src/env.dart:1 -> package:codelab_acp_protocol/codelab_acp_protocol.dart',
      ),
    );
  });

  test('reports dart:io and the IO transports in the ACP server', () {
    final tmp = Directory.systemTemp.createTempSync('guard_acp_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'src', 'server.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'dart:io';\nimport 'package:codelab_acp_transports/io.dart';\n",
      );
    final rule = rules.firstWhere(
      (r) => r.dir == 'packages/dart/codelab_agent_acp',
    );

    final violations = scan(
      tmp.path,
      PackageRule('.', forbidden: rule.forbidden),
    );

    expect(violations, hasLength(2));
    expect(violations.first, endsWith('lib/src/server.dart:1 -> dart:io'));
  });

  test('reports dart:io and ACP in the MCP client of the agent', () {
    final tmp = Directory.systemTemp.createTempSync('guard_mcp_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'src', 'client.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'dart:io';\n"
        "import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';\n",
      );
    final rule = rules.firstWhere(
      (r) => r.dir == 'packages/dart/codelab_agent_mcp',
    );

    final violations = scan(
      tmp.path,
      PackageRule('.', forbidden: rule.forbidden),
    );

    // Клиент MCP web-безопасен и не знает ACP (PKG-3; design.md change
    // `add-agent-mcp-client`, D14).
    expect(violations, hasLength(2));
    expect(violations.first, endsWith('lib/src/client.dart:1 -> dart:io'));
  });

  test('reports the IO package of the agent and client packages in the MCP '
      'client', () {
    final rule = rules.firstWhere(
      (r) => r.dir == 'packages/dart/codelab_agent_mcp',
    );

    expect(
      rule.forbidden,
      containsAll([
        'package:codelab_client_',
        'package:codelab_agent_io/',
        'package:flutter/',
      ]),
    );
  });

  test('reports Flutter and client packages in the agent binary', () {
    final tmp = Directory.systemTemp.createTempSync('guard_bin_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'src', 'serve.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'package:flutter/widgets.dart';\n"
        "import 'package:codelab_client_acp/codelab_client_acp.dart';\n"
        "import 'package:codelab_acp_transports/io.dart';\n",
      );
    final rule = rules.firstWhere((r) => r.dir == 'apps/codelab_agent');

    final violations = scan(
      tmp.path,
      PackageRule('.', forbidden: rule.forbidden),
    );

    // IO-транспорты бинарю разрешены: он composition root (AGENTS.md §5).
    expect(violations, hasLength(2));
    expect(
      violations.first,
      endsWith('lib/src/serve.dart:1 -> package:flutter/widgets.dart'),
    );
  });

  test('reports dart:io, Flutter and the IO transports in the client kit', () {
    final tmp = Directory.systemTemp.createTempSync('guard_kit_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'src', 'workspace.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'dart:io';\n"
        "import 'package:flutter/foundation.dart';\n"
        "import 'package:codelab_acp_transports/io.dart';\n"
        "import 'package:codelab_client_acp/codelab_client_acp.dart';\n",
      );
    final rule = rules.firstWhere(
      (r) => r.dir == 'packages/dart/codelab_client_core',
    );

    final violations = scan(
      tmp.path,
      PackageRule('.', forbidden: rule.forbidden),
    );

    // Kit — чистый Dart и web-безопасен (design D11 change
    // `extract-acp-client-kit`); ядро клиента ему разрешено.
    expect(violations, hasLength(3));
    expect(violations.first, endsWith('lib/src/workspace.dart:1 -> dart:io'));
  });

  test('reports Flutter in the client IO package, but not dart:io', () {
    final tmp = Directory.systemTemp.createTempSync('guard_client_io_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'src', 'stores.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'dart:io';\n"
        "import 'package:codelab_acp_transports/io.dart';\n"
        "import 'package:flutter/foundation.dart';\n",
      );
    final rule = rules.firstWhere(
      (r) => r.dir == 'packages/dart/codelab_client_io',
    );

    final violations = scan(
      tmp.path,
      PackageRule('.', forbidden: rule.forbidden),
    );

    // IO-адаптеры клиента — его единственное место для `dart:io` и
    // IO-транспортов вне app (design D2, D11 change `extract-acp-client-kit`).
    expect(
      violations.single,
      endsWith('lib/src/stores.dart:3 -> package:flutter/foundation.dart'),
    );
  });
  test('reports Flutter and the agent core in the terminal client', () {
    final tmp = Directory.systemTemp.createTempSync('guard_cli_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'src', 'run.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'dart:io';\n"
        "import 'package:codelab_acp_transports/io.dart';\n"
        "import 'package:codelab_agent_core/codelab_agent_core.dart';\n"
        "import 'package:flutter/foundation.dart';\n",
      );
    final rule = rules.firstWhere((r) => r.dir == 'apps/codelab_cli');

    final violations = scan(
      tmp.path,
      PackageRule('.', forbidden: rule.forbidden),
    );

    // CLI — composition root: dart:io и IO-транспорты ему разрешены, ядро
    // агента и Flutter — нет (design.md change `add-codelab-cli`, D3).
    expect(violations, hasLength(2));
    expect(
      violations.first,
      endsWith(
        'lib/src/run.dart:3 -> package:codelab_agent_core/codelab_agent_core.dart',
      ),
    );
  });

  test('allows the testing package only in the scenario driver of the '
      'terminal client', () {
    final tmp = Directory.systemTemp.createTempSync('guard_cli_testing_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    const import =
        "import 'package:codelab_acp_testing/codelab_acp_testing.dart';\n";
    File(p.join(tmp.path, 'lib', 'src', 'repl', 'repl.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(import);
    File(p.join(tmp.path, 'lib', 'src', 'scenario', 'driver.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(import);
    final rule = rules.firstWhere((r) => r.dir == 'apps/codelab_cli/lib/src');

    final violations = scan(
      tmp.path,
      PackageRule(
        'lib/src',
        forbidden: rule.forbidden,
        exclude: rule.exclude,
        sealExclude: rule.sealExclude,
      ),
    );

    // `test-scenario` — рабочая команда бинаря, поэтому тестовый пакет ему
    // разрешён, но только драйверу фикстур (design.md change
    // `add-codelab-cli`, D3).
    expect(
      violations.single,
      endsWith(
        'lib/src/repl/repl.dart:1 -> '
        'package:codelab_acp_testing/codelab_acp_testing.dart',
      ),
    );
  });

  test('allows the TUI package only in the TUI adapter of the terminal '
      'client', () {
    final tmp = Directory.systemTemp.createTempSync('guard_cli_tui_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    const import = "import 'package:dart_tui/dart_tui.dart';\n";
    for (final file in ['repl/repl.dart', 'tui/tui_app.dart']) {
      File(p.join(tmp.path, 'lib', 'src', file))
        ..createSync(recursive: true)
        ..writeAsStringSync(import);
    }
    File(p.join(tmp.path, 'lib', 'src', 'tui', 'core', 'tui_view.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync("${import}import 'dart:io';\n");
    final tuiRules = rules.where(
      (r) =>
          r.dir.startsWith('apps/codelab_cli/lib/src') &&
          r.forbidden.contains('package:dart_tui/'),
    );

    final violations = [
      for (final rule in tuiRules)
        ...scan(
          tmp.path,
          PackageRule(
            rule.dir.replaceFirst('apps/codelab_cli/', ''),
            forbidden: rule.forbidden,
            exclude: rule.exclude,
            sealExclude: rule.sealExclude,
          ),
        ),
    ];

    // dart_tui — только адаптер TUI, а ядро экрана `tui/core/` не знает ни
    // пакета, ни dart:io (design.md change `add-cli-tui`, D3; TUI-5).
    expect(violations, hasLength(3));
    expect(
      violations,
      containsAll([
        endsWith('lib/src/repl/repl.dart:1 -> package:dart_tui/dart_tui.dart'),
        endsWith(
          'lib/src/tui/core/tui_view.dart:1 -> package:dart_tui/dart_tui.dart',
        ),
        endsWith('lib/src/tui/core/tui_view.dart:2 -> dart:io'),
      ]),
    );
  });

  // Мост `codelab_setup`: основной барель чистый и не знает IO-пакет агента,
  // `lib/io.dart` его импортирует (design.md change `add-agent-configuration`,
  // D14; workspace-architecture «Основной барель моста импортирует IO-пакет
  // агента»).
  List<String> scanSetupBridge(Directory tmp) {
    final setupRules = rules.where(
      (r) => r.dir == 'packages/dart/codelab_setup',
    );
    expect(setupRules, isNotEmpty, reason: 'нет правила codelab_setup');
    return [
      for (final rule in setupRules)
        ...scan(
          tmp.path,
          PackageRule(
            '.',
            forbidden: rule.forbidden,
            exclude: rule.exclude,
            sealExclude: rule.sealExclude,
          ),
        ),
    ];
  }

  test('reports the IO package of the agent in the main barrel of the setup '
      'bridge only', () {
    final tmp = Directory.systemTemp.createTempSync('guard_setup_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    const import = "import 'package:codelab_agent_io/codelab_agent_io.dart';\n";
    for (final file in ['codelab_setup.dart', 'io.dart']) {
      File(p.join(tmp.path, 'lib', file))
        ..createSync(recursive: true)
        ..writeAsStringSync(import);
    }

    final violations = scanSetupBridge(tmp);

    expect(violations, hasLength(1));
    expect(
      violations.single,
      endsWith(
        'lib/codelab_setup.dart:1 -> '
        'package:codelab_agent_io/codelab_agent_io.dart',
      ),
    );
  });

  test('reports dart:io and a reference to io.dart in the main barrel of '
      'the setup bridge', () {
    final tmp = Directory.systemTemp.createTempSync('guard_setup_io_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'codelab_setup.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync("import 'dart:io';\nexport 'io.dart';\n");
    File(
      p.join(tmp.path, 'lib', 'io.dart'),
    ).writeAsStringSync("import 'dart:io';\nexport 'src/io/x.dart';\n");
    File(p.join(tmp.path, 'lib', 'src', 'io', 'x.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('');

    final violations = scanSetupBridge(tmp);

    // dart:io разрешён только io.dart и src/io/; основной барель не должен
    // ссылаться на них даже относительным путём (sealExclude).
    expect(violations, hasLength(2));
    expect(violations.first, endsWith('lib/codelab_setup.dart:1 -> dart:io'));
    expect(
      violations.last,
      endsWith('lib/codelab_setup.dart:2 -> io.dart (excluded file)'),
    );
  });

  test('reports Flutter, ACP and client packages in io.dart of the setup '
      'bridge', () {
    final tmp = Directory.systemTemp.createTempSync('guard_setup_acp_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'io.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'dart:io';\n"
        "import 'package:codelab_agent_io/codelab_agent_io.dart';\n"
        "import 'package:flutter/foundation.dart';\n"
        "import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';\n"
        "import 'package:codelab_client_core/codelab_client_core.dart';\n",
      );

    final violations = scanSetupBridge(tmp);

    expect(violations, hasLength(3));
    expect(
      violations,
      containsAll([
        endsWith('lib/io.dart:3 -> package:flutter/foundation.dart'),
        endsWith(
          'lib/io.dart:4 -> package:codelab_acp_protocol/codelab_acp_protocol.dart',
        ),
        endsWith(
          'lib/io.dart:5 -> package:codelab_client_core/codelab_client_core.dart',
        ),
      ]),
    );
  });

  // Сценарий workspace-architecture «http в мосте настроек» (change
  // `add-provider-setup-ui`, D8, D20): `package:http/http.dart` web-безопасен и
  // разрешён основному бареле, а клиент для `dart:io` — только `io.dart` и
  // `lib/src/io/`.
  test('allows package:http in the setup bridge but not its IO or browser '
      'clients outside io.dart', () {
    final tmp = Directory.systemTemp.createTempSync('guard_setup_http_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    void write(String path, String text) => File(p.join(tmp.path, path))
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    write('lib/codelab_setup.dart', "import 'package:http/http.dart';\n");
    write(
      'lib/src/provider/provider_check.dart',
      "import 'package:http/http.dart';\n"
          "import 'package:http/io_client.dart';\n"
          "import 'package:http/browser_client.dart';\n",
    );
    write('lib/io.dart', "import 'package:http/io_client.dart';\n");
    write(
      'lib/src/io/io_provider_check.dart',
      "import 'package:http/io_client.dart';\n",
    );

    final violations = scanSetupBridge(tmp);

    expect(violations, hasLength(2));
    expect(
      violations,
      containsAll([
        endsWith(
          'lib/src/provider/provider_check.dart:2 -> '
          'package:http/io_client.dart',
        ),
        endsWith(
          'lib/src/provider/provider_check.dart:3 -> '
          'package:http/browser_client.dart',
        ),
      ]),
    );
  });

  test('allows the IO barrel of the setup bridge only in run.dart of the '
      'terminal client', () {
    final tmp = Directory.systemTemp.createTempSync('guard_cli_setup_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    const import = "import 'package:codelab_setup/io.dart';\n";
    File(p.join(tmp.path, 'lib', 'src', 'run.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(import);
    File(p.join(tmp.path, 'lib', 'src', 'repl', 'repl.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(import);

    final violations = [
      for (final rule in rules.where(
        (r) =>
            r.dir == 'apps/codelab_cli/lib' &&
            r.forbidden.contains('package:codelab_setup/io.dart'),
      ))
        ...scan(
          tmp.path,
          PackageRule(
            'lib',
            forbidden: rule.forbidden,
            exclude: rule.exclude,
            sealExclude: rule.sealExclude,
          ),
        ),
    ];

    // `config check` — единственный потребитель моста в CLI; он живёт в
    // `run.dart` (design.md change `add-agent-configuration`, D14).
    expect(
      violations.single,
      endsWith('lib/src/repl/repl.dart:1 -> package:codelab_setup/io.dart'),
    );
  });

  // workspace-architecture «Автоматический сторож границ пакетов», сценарий
  // «IO-барель моста настроек вне run.dart CLI» (задача 3.4 change
  // `align-cross-cutting-specs`, D6): барель `lib/codelab_cli.dart` и `bin/`
  // не могут импортировать или реэкспортировать `codelab_setup/io.dart`.
  test('the IO barrel of the setup bridge is forbidden in the barrel and bin/ '
      'of the terminal client, allowed only in run.dart', () {
    final tmp = Directory.systemTemp.createTempSync('guard_cli_setup_all_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    const import = "import 'package:codelab_setup/io.dart';\n";
    for (final file in [
      'lib/codelab_cli.dart',
      'bin/codelab.dart',
      'lib/src/run.dart',
    ]) {
      File(p.join(tmp.path, file))
        ..createSync(recursive: true)
        ..writeAsStringSync(import);
    }

    final violations = [
      for (final rule in rules.where(
        (r) =>
            r.dir.startsWith('apps/codelab_cli') &&
            r.forbidden.contains('package:codelab_setup/io.dart'),
      ))
        ...scan(
          tmp.path,
          PackageRule(
            rule.dir.replaceFirst('apps/codelab_cli/', ''),
            forbidden: rule.forbidden,
            exclude: rule.exclude,
            sealExclude: rule.sealExclude,
          ),
        ),
    ];

    expect(
      violations,
      unorderedEquals([
        endsWith('lib/codelab_cli.dart:1 -> package:codelab_setup/io.dart'),
        endsWith('bin/codelab.dart:1 -> package:codelab_setup/io.dart'),
      ]),
    );
  });

  // IO-барель и тестовый сценарий встроенного агента в терминальном клиенте
  // (design.md change `add-embedded-agent-mode`, D3; задача 3.4;
  // workspace-architecture «IO-барель встроенного агента вне composition
  // root»): `io.dart` — только `composition_root.dart`, `testing.dart` — только
  // драйвер фикстур `lib/src/scenario/`.
  List<String> scanCliEmbedded(Directory tmp) => [
    for (final rule in rules.where(
      (r) =>
          r.dir == 'apps/codelab_cli/lib' &&
          r.forbidden.any((f) => f.startsWith('package:codelab_embedded/')),
    ))
      ...scan(
        tmp.path,
        PackageRule(
          'lib',
          forbidden: rule.forbidden,
          exclude: rule.exclude,
          sealExclude: rule.sealExclude,
        ),
      ),
  ];

  void writeCli(Directory tmp, Map<String, String> files) {
    files.forEach((file, content) {
      File(p.join(tmp.path, 'lib', file))
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
    });
  }

  test('allows the IO barrel of the embedded agent only in the composition '
      'root of the terminal client', () {
    final tmp = Directory.systemTemp.createTempSync('guard_cli_embedded_io_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    const import = "import 'package:codelab_embedded/io.dart';\n";
    writeCli(tmp, {
      'src/composition_root.dart': import,
      'src/run.dart': import,
      'src/repl/repl.dart': import,
      'src/scenario/agent_connector.dart': import,
      // Барель не должен реэкспортировать мост наружу.
      'codelab_cli.dart': "export 'package:codelab_embedded/io.dart';\n",
    });

    expect(
      scanCliEmbedded(tmp),
      unorderedEquals([
        endsWith('lib/src/run.dart:1 -> package:codelab_embedded/io.dart'),
        endsWith(
          'lib/src/repl/repl.dart:1 -> package:codelab_embedded/io.dart',
        ),
        endsWith(
          'lib/src/scenario/agent_connector.dart:1 -> '
          'package:codelab_embedded/io.dart',
        ),
        endsWith('lib/codelab_cli.dart:1 -> package:codelab_embedded/io.dart'),
      ]),
    );
  });

  test('allows the scripted opener of the embedded agent only in the '
      'fixture driver of the terminal client', () {
    final tmp = Directory.systemTemp.createTempSync(
      'guard_cli_embedded_testing_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));
    const import = "import 'package:codelab_embedded/testing.dart';\n";
    writeCli(tmp, {
      'src/scenario/agent_connector.dart': import,
      'src/composition_root.dart': import,
      'src/run.dart': import,
      'codelab_cli.dart': "export 'package:codelab_embedded/testing.dart';\n",
    });

    expect(
      scanCliEmbedded(tmp),
      unorderedEquals([
        endsWith(
          'lib/src/composition_root.dart:1 -> '
          'package:codelab_embedded/testing.dart',
        ),
        endsWith('lib/src/run.dart:1 -> package:codelab_embedded/testing.dart'),
        endsWith(
          'lib/codelab_cli.dart:1 -> package:codelab_embedded/testing.dart',
        ),
      ]),
    );
  });

  test('the entry point bin/ of the terminal client imports neither the IO '
      'barrel nor the scripted opener of the embedded agent', () {
    final tmp = Directory.systemTemp.createTempSync('guard_cli_embedded_bin_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'bin', 'codelab.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'package:codelab_embedded/io.dart';\n"
        "import 'package:codelab_embedded/testing.dart';\n"
        "import 'package:codelab_embedded/codelab_embedded.dart';\n",
      );
    final rule = rules.singleWhere((r) => r.dir == 'apps/codelab_cli/bin');

    final violations = scan(
      tmp.path,
      PackageRule('bin', forbidden: rule.forbidden),
    );

    expect(violations, hasLength(2));
    expect(
      violations.first,
      endsWith('bin/codelab.dart:1 -> package:codelab_embedded/io.dart'),
    );
  });

  test('the main barrel of the embedded agent is allowed everywhere in the '
      'terminal client', () {
    final tmp = Directory.systemTemp.createTempSync('guard_cli_embedded_main_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    writeCli(tmp, {
      'src/repl/repl.dart':
          "import 'package:codelab_embedded/codelab_embedded.dart';\n",
    });

    expect(scanCliEmbedded(tmp), isEmpty);
  });

  // IO-барель и сценарий модели встроенного агента в десктопном клиенте
  // (design.md change `add-embedded-agent-mode`, D3; задача 4.4;
  // workspace-architecture «IO-барель встроенного агента вне composition
  // root»; testing-quality «Тестовый сценарий не попадает в app»): `io.dart` —
  // только `lib/app/`, `testing.dart` — нигде в `lib/`.
  List<String> scanDesktopEmbedded(Directory tmp) => [
    for (final rule in rules.where(
      (r) =>
          r.dir == 'apps/codelab_desktop/lib' &&
          r.forbidden.any((f) => f.startsWith('package:codelab_embedded/')),
    ))
      ...scan(
        tmp.path,
        PackageRule(
          'lib',
          forbidden: rule.forbidden,
          exclude: rule.exclude,
          sealExclude: rule.sealExclude,
        ),
      ),
  ];

  void writeDesktop(Directory tmp, Map<String, String> files) {
    files.forEach((file, content) {
      File(p.join(tmp.path, 'lib', file))
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
    });
  }

  test('allows the IO barrel of the embedded agent only in lib/app/ of the '
      'desktop client', () {
    final tmp = Directory.systemTemp.createTempSync(
      'guard_desktop_embedded_io_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));
    const import = "import 'package:codelab_embedded/io.dart';\n";
    writeDesktop(tmp, {
      'app/app_scope.dart': import,
      'core/platform/x.dart': import,
      'features/workbench/application/connection_cubit.dart': import,
      'features/workbench/presentation/workbench_shell.dart': import,
    });

    expect(
      scanDesktopEmbedded(tmp),
      unorderedEquals([
        endsWith(
          'lib/core/platform/x.dart:1 -> package:codelab_embedded/io.dart',
        ),
        endsWith(
          'lib/features/workbench/application/connection_cubit.dart:1 -> '
          'package:codelab_embedded/io.dart',
        ),
        endsWith(
          'lib/features/workbench/presentation/workbench_shell.dart:1 -> '
          'package:codelab_embedded/io.dart',
        ),
      ]),
    );
  });

  test('forbids the scripted opener of the embedded agent everywhere in '
      'lib/ of the desktop client, lib/app/ included', () {
    final tmp = Directory.systemTemp.createTempSync(
      'guard_desktop_embedded_testing_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));
    const import = "import 'package:codelab_embedded/testing.dart';\n";
    writeDesktop(tmp, {
      'app/app_scope.dart': import,
      'features/workbench/application/connection_cubit.dart': import,
    });

    expect(
      scanDesktopEmbedded(tmp),
      unorderedEquals([
        endsWith(
          'lib/app/app_scope.dart:1 -> package:codelab_embedded/testing.dart',
        ),
        endsWith(
          'lib/features/workbench/application/connection_cubit.dart:1 -> '
          'package:codelab_embedded/testing.dart',
        ),
      ]),
    );
  });

  test('the main barrel of the embedded agent is allowed everywhere in the '
      'desktop client', () {
    final tmp = Directory.systemTemp.createTempSync(
      'guard_desktop_embedded_main_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));
    writeDesktop(tmp, {
      'features/workbench/application/connection_cubit.dart':
          "import 'package:codelab_embedded/codelab_embedded.dart';\n",
    });

    expect(scanDesktopEmbedded(tmp), isEmpty);
  });

  // IO-барель моста настроек в десктопном клиенте (design.md change
  // `add-provider-setup-ui`, D20; workspace-architecture «IO-барель моста
  // настроек вне composition root app», «dart:io в presentation настроек»):
  // `codelab_setup/io.dart` — только `lib/app/`; `presentation/` настроек не
  // знает ни его, ни `dart:io` (SETUP-9).
  List<String> scanDesktopSetup(Directory tmp) {
    final setupRules = rules.where(
      (r) =>
          r.dir.startsWith('apps/codelab_desktop/lib') &&
          r.forbidden.any(
            (f) => f == 'package:codelab_setup/io.dart' || f == 'dart:io',
          ),
    );
    expect(
      setupRules,
      isNotEmpty,
      reason: 'нужны правила codelab_setup/io.dart и dart:io для desktop',
    );
    return [
      for (final rule in setupRules)
        ...scan(
          tmp.path,
          PackageRule(
            rule.dir == 'apps/codelab_desktop/lib' ? 'lib' : 'lib/presentation',
            forbidden: rule.forbidden,
            exclude: rule.exclude,
            sealExclude: rule.sealExclude,
          ),
        ),
    ];
  }

  test('allows the IO barrel of the settings bridge only in lib/app/ of the '
      'desktop client', () {
    final tmp = Directory.systemTemp.createTempSync('guard_desktop_setup_io_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    const import = "import 'package:codelab_setup/io.dart';\n";
    writeDesktop(tmp, {
      'app/app_scope.dart': import,
      'features/settings/application/provider_settings_cubit.dart': import,
    });

    expect(
      scanDesktopSetup(tmp),
      unorderedEquals([
        endsWith(
          'lib/features/settings/application/provider_settings_cubit.dart:1 '
          '-> package:codelab_setup/io.dart',
        ),
      ]),
    );
  });

  test('forbids dart:io and the IO barrel of the settings bridge in the '
      'settings presentation of the desktop client', () {
    final tmp = Directory.systemTemp.createTempSync(
      'guard_desktop_settings_presentation_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));
    final presentation = Directory(p.join(tmp.path, 'lib', 'presentation'))
      ..createSync(recursive: true);
    File(p.join(presentation.path, 'page.dart')).writeAsStringSync(
      "import 'dart:io';\n"
      "import 'package:codelab_setup/io.dart';\n",
    );
    File(
      p.join(presentation.path, 'ok.dart'),
    ).writeAsStringSync("import 'dart:async';\n");
    final presentationRule = rules.firstWhere(
      (r) => r.dir == 'apps/codelab_desktop/lib/features/settings/presentation',
    );

    final violations = scan(
      tmp.path,
      PackageRule('lib', forbidden: presentationRule.forbidden),
    );

    expect(
      violations,
      unorderedEquals([
        endsWith('lib/presentation/page.dart:1 -> dart:io'),
        endsWith(
          'lib/presentation/page.dart:2 -> package:codelab_setup/io.dart',
        ),
      ]),
    );
  });

  // Onboarding app (change `add-app-onboarding`, задача 1.7; design.md D15;
  // spec workspace-architecture «Onboarding app без dart:io»). Красный до
  // задачи 1.8: правила для каталога в `rules.dart` ещё нет, поэтому
  // фикстура с `dart:io` не ловится.
  group('onboarding desktop-клиента', () {
    const onboardingDir = 'apps/codelab_desktop/lib/features/onboarding';

    test('rules.dart содержит правило с запретом dart:io', () {
      final matching = rules.where((r) => r.dir == onboardingDir);

      expect(matching, hasLength(1), reason: 'нужно правило $onboardingDir');
      expect(matching.single.forbidden, contains('dart:io'));
    });

    test('ловит dart:io в application и presentation onboarding, '
        'не трогает чистый файл', () {
      final tmp = Directory.systemTemp.createTempSync('guard_onboarding_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      for (final layer in ['application', 'presentation']) {
        final dir = Directory(p.join(tmp.path, 'lib', layer))
          ..createSync(recursive: true);
        File(
          p.join(dir.path, 'bad.dart'),
        ).writeAsStringSync("import 'dart:io';\n");
        File(
          p.join(dir.path, 'ok.dart'),
        ).writeAsStringSync("import 'dart:async';\n");
      }
      // Правило берётся из rules.dart; пути правила относительны каталога.
      final rule = rules.where((r) => r.dir == onboardingDir).toList();
      expect(rule, hasLength(1), reason: 'нужно правило $onboardingDir');

      final violations = scan(
        tmp.path,
        PackageRule('lib', forbidden: rule.single.forbidden),
      );

      expect(
        violations,
        unorderedEquals([
          endsWith('lib/application/bad.dart:1 -> dart:io'),
          endsWith('lib/presentation/bad.dart:1 -> dart:io'),
        ]),
      );
    });
  });

  // Встроенный агент `codelab_embedded` (design.md change
  // `add-embedded-agent-mode`, D3): основной барель чист и не знает IO-пакет
  // агента, `io.dart` и `testing.dart` вне запретов `webUnsafe`, но без ссылок
  // снаружи (sealExclude). Пакета на момент итерации 1.7 ещё нет: правила
  // проверяются на временном каталоге, а общий цикл выше краснеет по причине
  // «пакет не существует» до задачи 1.9.
  List<String> scanEmbedded(Directory tmp) {
    final embeddedRules = rules.where(
      (r) => r.dir == 'packages/dart/codelab_embedded',
    );
    expect(
      embeddedRules,
      hasLength(2),
      reason: 'нужны два правила packages/dart/codelab_embedded',
    );
    return [
      for (final rule in embeddedRules)
        ...scan(
          tmp.path,
          PackageRule(
            '.',
            forbidden: rule.forbidden,
            exclude: rule.exclude,
            sealExclude: rule.sealExclude,
          ),
        ),
    ];
  }

  void writeLib(Directory tmp, String file, String content) {
    File(p.join(tmp.path, 'lib', file))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  test('reports the IO package of the agent in the main barrel of the '
      'embedded agent only', () {
    final tmp = Directory.systemTemp.createTempSync('guard_embedded_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    const import = "import 'package:codelab_agent_io/codelab_agent_io.dart';\n";
    for (final file in [
      'codelab_embedded.dart',
      'src/agent.dart',
      'io.dart',
      'src/io/opener.dart',
    ]) {
      writeLib(tmp, file, import);
    }

    final violations = scanEmbedded(tmp);

    expect(violations, hasLength(2));
    expect(
      violations,
      containsAll([
        endsWith(
          'lib/codelab_embedded.dart:1 -> '
          'package:codelab_agent_io/codelab_agent_io.dart',
        ),
        endsWith(
          'lib/src/agent.dart:1 -> '
          'package:codelab_agent_io/codelab_agent_io.dart',
        ),
      ]),
    );
  });

  test('reports dart:io and references to io.dart and testing.dart in the '
      'main barrel of the embedded agent', () {
    final tmp = Directory.systemTemp.createTempSync('guard_embedded_io_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    writeLib(
      tmp,
      'codelab_embedded.dart',
      "import 'dart:io';\nexport 'io.dart';\nexport 'testing.dart';\n",
    );
    writeLib(tmp, 'io.dart', "import 'dart:io';\n");
    writeLib(tmp, 'testing.dart', "import 'dart:io';\n");

    final violations = scanEmbedded(tmp);

    expect(violations, hasLength(3));
    expect(
      violations.first,
      endsWith('lib/codelab_embedded.dart:1 -> dart:io'),
    );
    expect(
      violations,
      containsAll([
        endsWith('lib/codelab_embedded.dart:2 -> io.dart (excluded file)'),
        endsWith('lib/codelab_embedded.dart:3 -> testing.dart (excluded file)'),
      ]),
    );
  });

  test('reports Flutter, UI and client packages in io.dart and testing.dart '
      'of the embedded agent', () {
    final tmp = Directory.systemTemp.createTempSync('guard_embedded_ui_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    const imports =
        "import 'package:flutter/foundation.dart';\n"
        "import 'package:fluent_ui/fluent_ui.dart';\n"
        "import 'package:codelab_ui/codelab_ui.dart';\n"
        "import 'package:codelab_client_core/codelab_client_core.dart';\n"
        "import 'package:codelab_agent_io/codelab_agent_io.dart';\n";
    writeLib(tmp, 'io.dart', imports);
    writeLib(tmp, 'testing.dart', imports);

    final violations = scanEmbedded(tmp);

    // Четыре запрета на каждый из двух файлов; IO-пакет агента им разрешён.
    expect(violations, hasLength(8));
    expect(violations, isNot(contains(contains('package:codelab_agent_io/'))));
  });

  test('allows the ACP packages and the web-safe transports in the main '
      'barrel of the embedded agent', () {
    final tmp = Directory.systemTemp.createTempSync('guard_embedded_acp_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    writeLib(
      tmp,
      'codelab_embedded.dart',
      "import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';\n"
          "import 'package:codelab_acp_transports/codelab_acp_transports.dart';\n"
          "import 'package:codelab_agent_acp/codelab_agent_acp.dart';\n"
          "import 'package:codelab_agent_mcp/codelab_agent_mcp.dart';\n"
          "import 'package:codelab_agent_core/codelab_agent_core.dart';\n",
    );

    expect(scanEmbedded(tmp), isEmpty);
  });

  // Сценарий модели `LlmScript` (design.md change `add-embedded-agent-mode`,
  // D8, задача 2.9): основной барель `codelab_agent_io` на него не ссылается,
  // а `testing.dart` импортируют только бинарь, `codelab_embedded/lib/src/testing/`
  // и тесты. Так сценарий структурно не попадает в рабочую сборку клиентов.
  test('reports a reference to the scripted layer in the main barrel of the '
      'IO package of the agent only', () {
    final tmp = Directory.systemTemp.createTempSync('guard_scripted_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(
      p.join(tmp.path, 'pubspec.yaml'),
    ).writeAsStringSync('name: codelab_agent_io\n');
    writeLib(
      tmp,
      'codelab_agent_io.dart',
      "export 'src/scripted/llm_script.dart';\n",
    );
    writeLib(tmp, 'src/config/loader.dart', "import '../scripted/x.dart';\n");
    writeLib(tmp, 'testing.dart', "export 'src/scripted/llm_script.dart';\n");
    writeLib(tmp, 'src/scripted/x.dart', "import '../env/y.dart';\n");
    final ioRules = rules.where(
      (r) => r.dir == 'packages/dart/codelab_agent_io' && r.exclude.isNotEmpty,
    );
    expect(ioRules, hasLength(1), reason: 'нет правила на сценарий модели');

    final violations = [
      for (final rule in ioRules)
        ...scan(
          tmp.path,
          PackageRule(
            '.',
            forbidden: rule.forbidden,
            exclude: rule.exclude,
            sealExclude: rule.sealExclude,
          ),
        ),
    ];

    expect(violations, hasLength(2));
    expect(
      violations,
      containsAll([
        endsWith(
          'lib/codelab_agent_io.dart:1 -> src/scripted/llm_script.dart '
          '(excluded file)',
        ),
        endsWith(
          'lib/src/config/loader.dart:1 -> ../scripted/x.dart (excluded file)',
        ),
      ]),
    );
  });

  test('allows agent_io/testing.dart only in the binary, the testing layer '
      'of the embedded agent and tests', () {
    const import = "import 'package:codelab_agent_io/testing.dart';\n";
    final tmp = Directory.systemTemp.createTempSync('guard_scripted_use_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    writeLib(tmp, 'src/testing/scripted_opener.dart', import);
    writeLib(tmp, 'src/io/opener.dart', import);
    writeLib(tmp, 'src/assemble.dart', import);
    writeLib(tmp, 'io.dart', import);

    final embedded = [
      for (final rule in rules.where(
        (r) => r.dir == 'packages/dart/codelab_embedded/lib',
      ))
        ...scan(
          tmp.path,
          PackageRule(
            'lib',
            forbidden: rule.forbidden,
            exclude: rule.exclude,
            sealExclude: rule.sealExclude,
          ),
        ),
    ];

    expect(embedded, hasLength(3));
    expect(
      embedded,
      containsAll([
        endsWith(
          'lib/src/io/opener.dart:1 -> package:codelab_agent_io/testing.dart',
        ),
        endsWith(
          'lib/src/assemble.dart:1 -> package:codelab_agent_io/testing.dart',
        ),
        endsWith('lib/io.dart:1 -> package:codelab_agent_io/testing.dart'),
      ]),
    );

    // Мост настроек агента сценарий тоже не импортирует.
    final setup = tmp.createTempSync('setup_');
    writeLib(setup, 'io.dart', import);
    final setupViolations = [
      for (final rule in rules.where(
        (r) => r.dir == 'packages/dart/codelab_setup',
      ))
        ...scan(
          setup.path,
          PackageRule(
            '.',
            forbidden: rule.forbidden,
            exclude: rule.exclude,
            sealExclude: rule.sealExclude,
          ),
        ),
    ];
    expect(
      setupViolations.single,
      endsWith('lib/io.dart:1 -> package:codelab_agent_io/testing.dart'),
    );
  });

  test('allows agent_mcp/testing.dart only in the testing layer of the '
      'embedded agent', () {
    const import = "import 'package:codelab_agent_mcp/testing.dart';\n";
    final tmp = Directory.systemTemp.createTempSync('guard_mcp_testing_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    writeLib(tmp, 'src/testing/fake_mcp_http_host.dart', import);
    writeLib(tmp, 'testing.dart', import);
    writeLib(tmp, 'src/io/opener.dart', import);
    writeLib(tmp, 'io.dart', import);
    writeLib(tmp, 'src/assemble.dart', import);

    final violations = [
      for (final rule in rules.where(
        (r) => r.dir == 'packages/dart/codelab_embedded/lib',
      ))
        ...scan(
          tmp.path,
          PackageRule(
            'lib',
            forbidden: rule.forbidden,
            exclude: rule.exclude,
            sealExclude: rule.sealExclude,
          ),
        ),
    ];

    expect(violations, hasLength(3));
    expect(
      violations,
      containsAll([
        endsWith(
          'lib/src/io/opener.dart:1 -> package:codelab_agent_mcp/testing.dart',
        ),
        endsWith('lib/io.dart:1 -> package:codelab_agent_mcp/testing.dart'),
        endsWith(
          'lib/src/assemble.dart:1 -> package:codelab_agent_mcp/testing.dart',
        ),
      ]),
    );
  });

  // Дыра, найденная ревью итерации 2: правило первого уровня снимает запреты
  // с `io.dart`, `src/io/` и `testing.dart` целиком, поэтому ссылки между ними
  // оно не видит. Открыватель настольных хостов не должен тянуть сценарий
  // модели (D8, D3) ни пакетным, ни относительным путём.
  test('reports references from io.dart and src/io/ to the testing layer of '
      'the embedded agent', () {
    final tmp = Directory.systemTemp.createTempSync('guard_embedded_seal_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(
      p.join(tmp.path, 'pubspec.yaml'),
    ).writeAsStringSync('name: codelab_embedded\n');
    writeLib(
      tmp,
      'io.dart',
      "export 'package:codelab_embedded/testing.dart';\n",
    );
    writeLib(
      tmp,
      'src/io/opener.dart',
      "import '../testing/scripted_opener.dart';\n"
          "import '../../testing.dart';\n",
    );
    writeLib(
      tmp,
      'testing.dart',
      "export 'src/testing/scripted_opener.dart';\n",
    );
    writeLib(tmp, 'src/testing/scripted_opener.dart', '');
    final rule = rules.singleWhere(
      (r) => r.dir == 'packages/dart/codelab_embedded/lib',
    );

    final violations = scan(
      tmp.path,
      PackageRule(
        'lib',
        forbidden: rule.forbidden,
        exclude: rule.exclude,
        sealExclude: rule.sealExclude,
      ),
    );

    expect(violations, hasLength(3), reason: violations.join('\n'));
    expect(violations, everyElement(endsWith('(excluded file)')));
  });

  // Терминал пользователя в десктопном клиенте (design.md change
  // `add-integrated-terminal`, D11; задача 1.3): модель эмулятора `xterm2_core`
  // — только feature `terminal`, виджеты `xterm2` — только её presentation,
  // application без Flutter, PTY-пакет `pty2` — только адаптер процессов.
  group('terminal of the desktop client (D11)', () {
    // Правило десктопа из rules.dart, запрещающее [prefix] в [ruleDir];
    // переносится на временный каталог ([scanDir]). Нет правила — тест красный.
    PackageRule desktopRuleFor(
      String prefix, {
      String ruleDir = 'apps/codelab_desktop/lib',
      String scanDir = 'lib',
    }) {
      final matching = rules.where(
        (r) => r.dir == ruleDir && r.forbidden.contains(prefix),
      );
      expect(
        matching,
        hasLength(1),
        reason: 'в rules.dart нет ровно одного правила $ruleDir для $prefix',
      );
      final rule = matching.single;
      return PackageRule(
        scanDir,
        forbidden: rule.forbidden,
        exclude: rule.exclude,
        sealExclude: rule.sealExclude,
      );
    }

    Directory tmpDesktop(String name, Map<String, String> files) {
      final tmp = Directory.systemTemp.createTempSync(name);
      addTearDown(() => tmp.deleteSync(recursive: true));
      files.forEach((file, content) {
        File(p.join(tmp.path, 'lib', file))
          ..createSync(recursive: true)
          ..writeAsStringSync(content);
      });
      return tmp;
    }

    test('reports xterm2_core outside features/terminal/', () {
      const import = "import 'package:xterm2_core/xterm2_core.dart';\n";
      final tmp = tmpDesktop('guard_term_core_', {
        'features/terminal/application/terminal_tabs_cubit.dart': import,
        'features/terminal/presentation/terminal_pane.dart': import,
        'features/workbench/application/workbench_cubit.dart': import,
        'core/platform/x.dart': import,
      });

      final violations = scan(tmp.path, desktopRuleFor('package:xterm2_core/'));

      expect(violations, hasLength(2), reason: violations.join('\n'));
      expect(
        violations,
        containsAll([
          endsWith(
            'lib/features/workbench/application/workbench_cubit.dart:1 -> '
            'package:xterm2_core/xterm2_core.dart',
          ),
          endsWith(
            'lib/core/platform/x.dart:1 -> package:xterm2_core/xterm2_core.dart',
          ),
        ]),
      );
    });

    test('reports xterm2 outside features/terminal/presentation/', () {
      const import = "import 'package:xterm2/xterm2.dart';\n";
      final tmp = tmpDesktop('guard_term_view_', {
        'features/terminal/presentation/terminal_pane.dart': import,
        'features/terminal/application/terminal_tabs_cubit.dart': import,
        'features/workbench/presentation/workbench_shell.dart': import,
      });

      final violations = scan(tmp.path, desktopRuleFor('package:xterm2/'));

      expect(violations, hasLength(2), reason: violations.join('\n'));
      expect(
        violations,
        containsAll([
          endsWith(
            'lib/features/terminal/application/terminal_tabs_cubit.dart:1 -> '
            'package:xterm2/xterm2.dart',
          ),
          endsWith(
            'lib/features/workbench/presentation/workbench_shell.dart:1 -> '
            'package:xterm2/xterm2.dart',
          ),
        ]),
      );
    });

    test(
      'reports the PTY package outside core/platform/user_shell_launcher.dart',
      () {
        const import = "import 'package:pty2/pty2.dart';\n";
        final tmp = tmpDesktop('guard_term_pty_', {
          'core/platform/user_shell_launcher.dart': import,
          'features/terminal/application/terminal_tabs_cubit.dart': import,
          'core/platform/working_directory_provider.dart': import,
        });

        final violations = scan(tmp.path, desktopRuleFor('package:pty2/'));

        expect(violations, hasLength(2), reason: violations.join('\n'));
        expect(
          violations,
          containsAll([
            endsWith(
              'lib/features/terminal/application/terminal_tabs_cubit.dart:1 -> '
              'package:pty2/pty2.dart',
            ),
            endsWith(
              'lib/core/platform/working_directory_provider.dart:1 -> '
              'package:pty2/pty2.dart',
            ),
          ]),
        );
      },
    );

    // Задача 2.10 (D11, «`url_launcher` (Q16)»): открытие адреса — нативный
    // API, зависимость разрешена только в `lib/core/platform/`.
    test('reports url_launcher outside core/platform/', () {
      const import = "import 'package:url_launcher/url_launcher.dart';\n";
      final tmp = tmpDesktop('guard_term_url_', {
        'core/platform/external_link_opener.dart': import,
        'features/terminal/presentation/terminal_pane.dart': import,
        'features/terminal/application/terminal_tabs_cubit.dart': import,
      });

      final violations = scan(
        tmp.path,
        desktopRuleFor('package:url_launcher/'),
      );

      expect(violations, hasLength(2), reason: violations.join('\n'));
      expect(
        violations,
        containsAll([
          endsWith(
            'lib/features/terminal/presentation/terminal_pane.dart:1 -> '
            'package:url_launcher/url_launcher.dart',
          ),
          endsWith(
            'lib/features/terminal/application/terminal_tabs_cubit.dart:1 -> '
            'package:url_launcher/url_launcher.dart',
          ),
        ]),
      );
    });

    // Задача 2.0 (D11, правило 3): application терминала не знает Flutter.
    // Правила в rules.dart нет, пока нет каталога (задача 2.2) — тест красный
    // по причине «нет правила».
    test('reports Flutter in features/terminal/application/', () {
      const dir = 'apps/codelab_desktop/lib/features/terminal/application';
      final tmp = tmpDesktop('guard_term_flutter_', {
        'features/terminal/application/terminal_tabs_cubit.dart':
            "import 'package:flutter/foundation.dart';\n"
            "import 'package:flutter/widgets.dart';\n",
        'features/terminal/application/terminal_tab.dart':
            "import 'package:xterm2_core/xterm2_core.dart';\n",
      });

      final violations = scan(
        tmp.path,
        desktopRuleFor(
          'package:flutter/',
          ruleDir: dir,
          scanDir: 'lib/features/terminal/application',
        ),
      );

      expect(violations, hasLength(2), reason: violations.join('\n'));
      expect(violations, everyElement(contains('terminal_tabs_cubit.dart')));
    });

    // Задача 2.0 (D11, правило 5; D3, «ZModem выключен»): `xterm.dart`
    // реэкспортирует `zmodem.dart`, поэтому запрещены и сам пакет, и оба пути;
    // presentation берёт виджеты из `package:xterm2/ui.dart`.
    test('reports zmodem and the xterm2 entry points that re-export it', () {
      final tmp = tmpDesktop('guard_term_zmodem_', {
        'features/terminal/presentation/a.dart':
            "import 'package:zmodem/zmodem.dart';\n",
        'features/terminal/presentation/b.dart':
            "import 'package:xterm2/xterm.dart';\n",
        'features/terminal/presentation/c.dart':
            "import 'package:xterm2/zmodem.dart';\n",
        'features/terminal/presentation/ok.dart':
            "import 'package:xterm2/ui.dart';\n",
        'core/platform/d.dart': "import 'package:zmodem/zmodem.dart';\n",
      });

      final violations = scan(tmp.path, desktopRuleFor('package:zmodem/'));

      expect(violations, hasLength(4), reason: violations.join('\n'));
      expect(
        violations,
        containsAll([
          endsWith('presentation/a.dart:1 -> package:zmodem/zmodem.dart'),
          endsWith('presentation/b.dart:1 -> package:xterm2/xterm.dart'),
          endsWith('presentation/c.dart:1 -> package:xterm2/zmodem.dart'),
          endsWith('core/platform/d.dart:1 -> package:zmodem/zmodem.dart'),
        ]),
      );
      expect(violations, isNot(contains(contains('ok.dart'))));
    });

    test(
      'allows package:xterm2/ui.dart in features/terminal/presentation/',
      () {
        final tmp = tmpDesktop('guard_term_ui_', {
          'features/terminal/presentation/terminal_pane.dart':
              "import 'package:xterm2/ui.dart';\n",
        });

        expect(scan(tmp.path, desktopRuleFor('package:zmodem/')), isEmpty);
        expect(scan(tmp.path, desktopRuleFor('package:xterm2/')), isEmpty);
      },
    );
  });

  // Markdown в ленте desktop (design.md change `add-desktop-markdown`, D2,
  // D10): парсер и подсветка живут только в `codelab_ui/lib/src/rendering/`,
  // Material/Cupertino и их производные запрещены в kit и app, а открытие
  // внешних ссылок - только в `lib/core/platform/` app.
  //
  // Прогоняет все правила, чей `dir` - [ruleDir], на временном дереве
  // [files] (путь относительно `lib/` -> содержимое) и возвращает нарушения.
  List<String> scanMarkdownRules(String ruleDir, Map<String, String> files) {
    final tmp = Directory.systemTemp.createTempSync('guard_markdown_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    files.forEach((path, content) {
      File(p.join(tmp.path, 'lib', path))
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
    });
    final matched = rules.where((r) => r.dir == ruleDir).toList();
    expect(matched, isNotEmpty, reason: 'нет правил для $ruleDir');
    return [
      for (final rule in matched)
        ...scan(
          tmp.path,
          PackageRule(
            'lib',
            forbidden: rule.forbidden,
            exclude: rule.exclude,
            sealExclude: rule.sealExclude,
          ),
        ),
    ];
  }

  test('allows the markdown parser and highlighter only in the rendering '
      'layer of codelab_ui', () {
    final violations = scanMarkdownRules('packages/flutter/codelab_ui/lib', {
      'src/rendering/markdown.dart':
          "import 'package:gpt_markdown/gpt_markdown.dart';\n"
          "import 'package:val_highlight/val_highlight.dart';\n",
      'src/feed/row.dart':
          "import 'package:gpt_markdown/gpt_markdown.dart';\n"
          "import 'package:val_highlight/val_highlight.dart';\n",
    });

    expect(
      violations,
      unorderedEquals([
        endsWith(
          'lib/src/feed/row.dart:1 -> package:gpt_markdown/gpt_markdown.dart',
        ),
        endsWith(
          'lib/src/feed/row.dart:2 -> package:val_highlight/val_highlight.dart',
        ),
      ]),
    );
  });

  // workspace-architecture «Плагин перетаскивания из ОС только в адаптере
  // платформы», сценарий «Плагин в ките» (задача 3.6 change
  // `align-cross-cutting-specs`, D6): `desktop_drop` запрещён в
  // `codelab_ui/lib`; разрешён только `core/platform/os_drop_region.dart` app.
  test('reports the OS drag-and-drop plugin imported by the UI kit', () {
    final violations = scanMarkdownRules('packages/flutter/codelab_ui/lib', {
      'src/x.dart': "import 'package:desktop_drop/desktop_drop.dart';\n",
    });

    expect(violations, hasLength(1), reason: violations.join('\n'));
    expect(
      violations.single,
      endsWith('lib/src/x.dart:1 -> package:desktop_drop/desktop_drop.dart'),
    );
  });

  test('forbids Material, Cupertino, highlight/latex widgets and SVG in '
      'codelab_ui and the desktop app, even in the rendering layer', () {
    const import =
        "import 'package:material_ui/material_ui.dart';\n"
        "import 'package:cupertino_ui/cupertino_ui.dart';\n"
        "import 'package:val_highlight_flutter/val_highlight_flutter.dart';\n"
        "import 'package:val_latex_flutter/val_latex_flutter.dart';\n"
        "import 'package:flutter_svg/flutter_svg.dart';\n";
    for (final dir in [
      'packages/flutter/codelab_ui/lib',
      'apps/codelab_desktop/lib',
    ]) {
      final violations = scanMarkdownRules(dir, {
        'src/rendering/code_block.dart': import,
        'features/x.dart': import,
      });

      expect(
        violations,
        hasLength(10),
        reason: '$dir:\n${violations.join('\n')}',
      );
      expect(
        violations,
        containsAll([
          endsWith(
            'rendering/code_block.dart:1 -> package:material_ui/material_ui.dart',
          ),
          endsWith(
            'rendering/code_block.dart:5 -> package:flutter_svg/flutter_svg.dart',
          ),
        ]),
        reason: dir,
      );
    }
  });

  test('does not mistake val_highlight_flutter for the allowed '
      'val_highlight in the rendering layer', () {
    final violations = scanMarkdownRules('packages/flutter/codelab_ui/lib', {
      'src/rendering/a.dart':
          "import 'package:val_highlight/val_highlight.dart';\n"
          "import 'package:val_highlight_flutter/val_highlight_flutter.dart';\n",
    });

    expect(violations.single, contains('package:val_highlight_flutter/'));
  });

  test('allows url_launcher only in the platform layer of the desktop app', () {
    final violations = scanMarkdownRules('apps/codelab_desktop/lib', {
      'core/platform/external_link_opener.dart':
          "import 'package:url_launcher/url_launcher.dart';\n",
      'features/workbench/link.dart':
          "import 'package:url_launcher/url_launcher.dart';\n",
    });

    expect(
      violations.single,
      endsWith(
        'features/workbench/link.dart:1 -> '
        'package:url_launcher/url_launcher.dart',
      ),
    );
  });

  // Системный акцент app (design.md change `add-app-appearance-page`, D1, D7;
  // задача 4.9): пакет `system_theme` — нативный плагин и инфраструктура
  // (`AGENTS.md` §11); его импортирует только адаптер
  // `core/platform/system_accent_source.dart`, остальной код видит порт
  // `SystemAccentSource`. Правила в `rules.dart` ещё нет — тест красный по
  // причине «нет правила».
  test(
    'reports system_theme outside core/platform/system_accent_source.dart',
    () {
      const import = "import 'package:system_theme/system_theme.dart';\n";
      final matching = rules.where(
        (r) =>
            r.dir == 'apps/codelab_desktop/lib' &&
            r.forbidden.contains('package:system_theme/'),
      );
      expect(
        matching,
        hasLength(1),
        reason:
            'в rules.dart нет ровно одного правила apps/codelab_desktop/lib '
            'для package:system_theme/',
      );
      final rule = matching.single;
      expect(rule.exclude, ['core/platform/system_accent_source.dart']);

      final tmp = Directory.systemTemp.createTempSync('guard_system_theme_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      for (final file in const [
        'core/platform/system_accent_source.dart',
        'core/platform/user_shell_launcher.dart',
        'app/appearance/app_appearance_cubit.dart',
        'features/settings/presentation/appearance_page.dart',
      ]) {
        File(p.join(tmp.path, 'lib', file))
          ..createSync(recursive: true)
          ..writeAsStringSync(import);
      }

      final violations = scan(
        tmp.path,
        PackageRule(
          'lib',
          forbidden: rule.forbidden,
          exclude: rule.exclude,
          sealExclude: rule.sealExclude,
        ),
      );

      expect(violations, hasLength(3), reason: violations.join('\n'));
      expect(
        violations,
        isNot(contains(contains('system_accent_source.dart'))),
        reason: 'адаптер — единственное разрешённое место',
      );
      expect(
        violations,
        containsAll([
          endsWith(
            'lib/core/platform/user_shell_launcher.dart:1 -> '
            'package:system_theme/system_theme.dart',
          ),
          endsWith(
            'lib/app/appearance/app_appearance_cubit.dart:1 -> '
            'package:system_theme/system_theme.dart',
          ),
          endsWith(
            'lib/features/settings/presentation/appearance_page.dart:1 -> '
            'package:system_theme/system_theme.dart',
          ),
        ]),
      );
    },
  );

  // Перетаскивание из ОС (design.md change `add-empty-project-screen`, D3, D12;
  // задача 5.1; spec workspace-architecture «Плагин перетаскивания из ОС только
  // в адаптере платформы»): пакет `desktop_drop` — нативный плагин и
  // инфраструктура (`AGENTS.md` §11); его импортирует только адаптер
  // `core/platform/os_drop_region.dart`, остальной код видит список путей и
  // колбэки. Правила в `rules.dart` ещё нет — тест красный по причине «нет
  // правила».
  test('reports desktop_drop outside core/platform/os_drop_region.dart', () {
    const import = "import 'package:desktop_drop/desktop_drop.dart';\n";
    final matching = rules.where(
      (r) =>
          r.dir == 'apps/codelab_desktop/lib' &&
          r.forbidden.contains('package:desktop_drop/'),
    );
    expect(
      matching,
      hasLength(1),
      reason:
          'в rules.dart нет ровно одного правила apps/codelab_desktop/lib '
          'для package:desktop_drop/',
    );
    final rule = matching.single;
    expect(rule.exclude, ['core/platform/os_drop_region.dart']);

    final tmp = Directory.systemTemp.createTempSync('guard_desktop_drop_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    for (final file in const [
      'core/platform/os_drop_region.dart',
      'features/workbench/presentation/widgets/open_project_screen.dart',
      'features/workbench/application/settings_cubit.dart',
    ]) {
      File(p.join(tmp.path, 'lib', file))
        ..createSync(recursive: true)
        ..writeAsStringSync(import);
    }

    final violations = scan(
      tmp.path,
      PackageRule(
        'lib',
        forbidden: rule.forbidden,
        exclude: rule.exclude,
        sealExclude: rule.sealExclude,
      ),
    );

    // Адаптер нарушением не считается; виджет рабочего места и Cubit — да,
    // отчёт называет файл и импорт.
    expect(violations, hasLength(2), reason: violations.join('\n'));
    expect(
      violations,
      isNot(contains(contains('core/platform/os_drop_region.dart'))),
    );
    expect(
      violations,
      containsAll([
        endsWith(
          'lib/features/workbench/presentation/widgets/open_project_screen.dart:1 -> '
          'package:desktop_drop/desktop_drop.dart',
        ),
        endsWith(
          'lib/features/workbench/application/settings_cubit.dart:1 -> '
          'package:desktop_drop/desktop_drop.dart',
        ),
      ]),
    );
  });

  // Выбор файла темы (design.md change `add-app-appearance-page`, D1, D9;
  // задача 5.1): `file_selector` — системный диалог, то есть нативный API и
  // инфраструктура (`AGENTS.md` §11); его импортируют только адаптеры
  // `lib/core/platform/` (выбор папки проекта, сохранение CSV, выбор файла
  // темы), а Cubit-ы и виджеты видят порты. Правила в `rules.dart` ещё нет —
  // тест красный по причине «нет правила».
  test('reports file_selector outside core/platform/', () {
    const import = "import 'package:file_selector/file_selector.dart';\n";
    final matching = rules.where(
      (r) =>
          r.dir == 'apps/codelab_desktop/lib' &&
          r.forbidden.contains('package:file_selector/'),
    );
    expect(
      matching,
      hasLength(1),
      reason:
          'в rules.dart нет ровно одного правила apps/codelab_desktop/lib '
          'для package:file_selector/',
    );
    final rule = matching.single;
    expect(rule.exclude, ['core/platform/']);

    final tmp = Directory.systemTemp.createTempSync('guard_file_selector_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    for (final file in const [
      'core/platform/project_folder_picker.dart',
      'core/platform/theme_file_picker.dart',
      'features/settings/presentation/appearance_page.dart',
      'features/settings/application/appearance_settings_cubit.dart',
    ]) {
      File(p.join(tmp.path, 'lib', file))
        ..createSync(recursive: true)
        ..writeAsStringSync(import);
    }

    final violations = scan(
      tmp.path,
      PackageRule(
        'lib',
        forbidden: rule.forbidden,
        exclude: rule.exclude,
        sealExclude: rule.sealExclude,
      ),
    );

    expect(violations, hasLength(2), reason: violations.join('\n'));
    expect(
      violations,
      containsAll([
        endsWith(
          'lib/features/settings/presentation/appearance_page.dart:1 -> '
          'package:file_selector/file_selector.dart',
        ),
        endsWith(
          'lib/features/settings/application/appearance_settings_cubit.dart:1 '
          '-> package:file_selector/file_selector.dart',
        ),
      ]),
    );
  });

  // Панель Files: чтение файлов — дело `ProjectFiles` kit и `IoProjectFiles`,
  // а feature в app не знает `dart:io` (design.md change
  // `add-file-preview-and-tree`, D10).
  test('reports dart:io imported by the project files feature of the app', () {
    final tmp = Directory.systemTemp.createTempSync('guard_files_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'application', 'project_files_cubit.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync("import 'dart:io';\n");
    final rule = rules.singleWhere(
      (r) => r.dir == 'apps/codelab_desktop/lib/features/project_files',
    );

    final violations = scan(
      tmp.path,
      PackageRule('.', forbidden: rule.forbidden),
    );

    expect(violations, hasLength(1), reason: violations.join('\n'));
    expect(violations.single, endsWith('-> dart:io'));
  });

  // Application панели Usage не знает Flutter и `dart:io` (design.md change
  // `add-desktop-usage-pane`, D12; задача 1.1): правило обновления журнала и
  // CSV остаются чистыми, запись файла — только порт `lib/core/platform/`.
  test(
    'reports Flutter and dart:io imported by the usage pane application',
    () {
      final tmp = Directory.systemTemp.createTempSync('guard_usage_app_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File(p.join(tmp.path, 'lib', 'usage_csv.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          "import 'dart:io';\n"
          "import 'package:flutter/widgets.dart';\n"
          "import 'dart:async';\n",
        );
      final rule = rules.singleWhere(
        (r) => r.dir == 'apps/codelab_desktop/lib/features/usage/application',
      );

      final violations = scan(
        tmp.path,
        PackageRule('.', forbidden: rule.forbidden),
      );

      expect(
        violations,
        unorderedEquals([
          endsWith('lib/usage_csv.dart:1 -> dart:io'),
          endsWith('lib/usage_csv.dart:2 -> package:flutter/widgets.dart'),
        ]),
      );
    },
  );

  // Application панели Protocol не знает Flutter, `dart:io` и пакеты
  // отображения журнала (design.md change `redesign-protocol-pane`, D15):
  // область, фильтры, маппер и сборка JSON Lines остаются чистыми, запись
  // файла — только порт `lib/core/platform/`, а буфер журнала `LogBuffer`
  // приходит портом `LogRecordSource` из `lib/app/`.
  test('reports Flutter, dart:io and the log packages imported by the protocol '
      'pane application', () {
    final tmp = Directory.systemTemp.createTempSync('guard_protocol_app_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'lib', 'protocol_export.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'dart:io';\n"
        "import 'package:flutter/widgets.dart';\n"
        "import 'package:structured_log_flutter/structured_log_flutter.dart';\n"
        "import 'package:structured_log_fluent/structured_log_fluent.dart';\n"
        "import 'package:structured_log/structured_log.dart';\n"
        "import 'dart:convert';\n",
      );
    final rule = rules.singleWhere(
      (r) => r.dir == 'apps/codelab_desktop/lib/features/protocol/application',
    );

    final violations = scan(
      tmp.path,
      PackageRule('.', forbidden: rule.forbidden),
    );

    // `package:structured_log/` (уровни `LogLevel`) разрешён: фильтр Log
    // принимает `LogLevel`, как `LogViewerController`.
    expect(
      violations,
      unorderedEquals([
        endsWith('lib/protocol_export.dart:1 -> dart:io'),
        endsWith('lib/protocol_export.dart:2 -> package:flutter/widgets.dart'),
        endsWith(
          'lib/protocol_export.dart:3 -> '
          'package:structured_log_flutter/structured_log_flutter.dart',
        ),
        endsWith(
          'lib/protocol_export.dart:4 -> '
          'package:structured_log_fluent/structured_log_fluent.dart',
        ),
      ]),
    );
  });

  // Задача 5.5 change `add-app-general-page` (D1): архитектуру процесса даёт
  // `Abi.current()` из `dart:ffi`, и платформенный код app изолирован
  // (AGENTS.md §11): `dart:ffi` в `apps/codelab_desktop/lib` разрешён только
  // файлу `core/platform/build_info.dart`. Красный тест: правила в
  // `rules.dart` ещё нет, оно появится в задаче 5.6.
  group('dart:ffi в apps/codelab_desktop/lib (add-app-general-page, D1)', () {
    List<String> scanDesktop(Map<String, String> files) {
      final tmp = Directory.systemTemp.createTempSync('guard_ffi_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      files.forEach((path, content) {
        File(p.join(tmp.path, 'lib', path))
          ..createSync(recursive: true)
          ..writeAsStringSync(content);
      });
      return [
        for (final rule in rules.where(
          (r) => r.dir == 'apps/codelab_desktop/lib',
        ))
          ...scan(
            tmp.path,
            PackageRule(
              'lib',
              forbidden: rule.forbidden,
              exclude: rule.exclude,
              sealExclude: rule.sealExclude,
            ),
          ),
      ];
    }

    test('в rules.dart есть правило для dart:ffi с исключением build_info', () {
      final ffiRules = [
        for (final rule in rules)
          if (rule.dir == 'apps/codelab_desktop/lib' &&
              rule.forbidden.contains('dart:ffi'))
            rule,
      ];

      expect(ffiRules, hasLength(1));
      expect(ffiRules.single.exclude, ['core/platform/build_info.dart']);
    });

    test('reports dart:ffi outside core/platform/build_info.dart', () {
      final violations = scanDesktop({
        'core/platform/build_info.dart': "import 'dart:ffi';\n",
        'core/platform/other_port.dart': "import 'dart:ffi';\n",
        'features/settings/application/about.dart':
            "import 'dart:ffi' show Abi;\n",
        'app/app_scope.dart': "import 'dart:ffi';\n",
      });

      expect(
        violations,
        unorderedEquals([
          endsWith('lib/core/platform/other_port.dart:1 -> dart:ffi'),
          endsWith(
            'lib/features/settings/application/about.dart:1 -> dart:ffi',
          ),
          endsWith('lib/app/app_scope.dart:1 -> dart:ffi'),
        ]),
      );
    });

    test('other files may use BuildInfo: the exclusion is not sealed', () {
      final violations = scanDesktop({
        'core/platform/build_info.dart': "import 'dart:ffi';\n",
        'app/app_scope.dart': "import '../core/platform/build_info.dart';\n",
        'features/settings/application/about.dart':
            "import '../../../core/platform/build_info.dart';\n",
      });

      expect(violations, isEmpty, reason: violations.join('\n'));
    });
  });

  // Ядро клиента не зависит от языка интерфейса: intl и flutter_localizations
  // в `codelab_client_core` и `codelab_client_acp` запрещены (spec
  // workspace-architecture «intl в ядре клиента»; design.md change
  // `add-desktop-localization`, D6, D10). `webUnsafe` их не ловит: intl
  // web-безопасен.
  group('язык интерфейса не попадает в ядро клиента', () {
    for (final dir in [
      'packages/dart/codelab_client_core',
      'packages/dart/codelab_client_acp',
    ]) {
      for (final uri in [
        'package:intl/intl.dart',
        'package:flutter_localizations/flutter_localizations.dart',
      ]) {
        test('$dir: $uri запрещён правилом', () {
          final rule = rules.where((r) => r.dir == dir).toList();
          expect(rule, isNotEmpty, reason: '$dir не описан в rules.dart');
          final forbidden = [for (final r in rule) ...r.forbidden];
          expect(
            forbidden.any(uri.startsWith),
            isTrue,
            reason: 'правило $dir не запрещает $uri',
          );

          final tmp = Directory.systemTemp.createTempSync('guard_l10n_');
          addTearDown(() => tmp.deleteSync(recursive: true));
          File(p.join(tmp.path, 'lib', 'src', 'x.dart'))
            ..createSync(recursive: true)
            ..writeAsStringSync("import '$uri';\n");

          final violations = scan(
            tmp.path,
            PackageRule('.', forbidden: forbidden),
          );

          expect(violations.single, endsWith('lib/src/x.dart:1 -> $uri'));
        });
      }
    }
  });

  // `package:path` в kit (design.md change `unify-client-host-paths`, D4;
  // workspace-architecture «package:path в kit вне файлов путей»): разрешён
  // только двум файлам — выбор стиля пути по `cwd` сессии. Правило берётся из
  // rules.dart и переносится на временный пакет; нет правила — тест красный.
  test('reports package:path in the kit outside the two path files (D4)', () {
    final matching = rules.where(
      (r) =>
          r.dir == 'packages/dart/codelab_client_core' &&
          r.forbidden.contains('package:path/'),
    );
    expect(
      matching,
      hasLength(1),
      reason: 'в rules.dart нет ровно одного правила kit для package:path/',
    );
    final rule = matching.single;

    final tmp = Directory.systemTemp.createTempSync('guard_kit_path_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    for (final file in [
      'lib/src/workspace/client_workspace.dart',
      'lib/src/files/project_files_rules.dart',
      'lib/src/transcript/tool_row.dart',
    ]) {
      File(p.join(tmp.path, file))
        ..createSync(recursive: true)
        ..writeAsStringSync("import 'package:path/path.dart' as p;\n");
    }

    final violations = scan(
      tmp.path,
      PackageRule(
        '.',
        forbidden: rule.forbidden,
        exclude: rule.exclude,
        sealExclude: rule.sealExclude,
      ),
    );

    expect(violations, hasLength(1), reason: violations.join('\n'));
    expect(
      violations.single,
      endsWith(
        'lib/src/workspace/client_workspace.dart:1 -> package:path/path.dart',
      ),
    );
  });

  // D4: сканер видит только URI, а не `show`; верхнеуровневые `p.join` берут
  // стиль из ОС процесса. Поэтому импорт `path` в двух файлах kit обязан быть
  // с `show posix, windows, Context`.
  List<String> unrestrictedPathImports(File file) => [
    for (final line in file.readAsLinesSync())
      if (RegExp('^import [\'"]package:path/').hasMatch(line) &&
          !line.trimRight().endsWith('show posix, windows, Context;'))
        line,
  ];

  test('kit path files import package:path only with explicit contexts (D4)', () {
    for (final file in [
      'packages/dart/codelab_client_core/lib/src/files/project_files_rules.dart',
      'packages/dart/codelab_client_core/lib/src/transcript/tool_row.dart',
    ]) {
      final f = File(p.join(root, file));
      expect(unrestrictedPathImports(f), isEmpty, reason: file);
      expect(
        f.readAsStringSync(),
        matches(
          RegExp('[\\s\\S]*import [\'"]package:path/path.dart[\'"][\\s\\S]*'),
        ),
        reason: '$file: нет импорта package:path',
      );
    }
  });

  test('the show check rejects an unrestricted package:path import (D4)', () {
    final tmp = Directory.systemTemp.createTempSync('guard_kit_show_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File(p.join(tmp.path, 'a.dart'))
      ..writeAsStringSync("import 'package:path/path.dart' as p;\n");

    expect(unrestrictedPathImports(file), hasLength(1));
  });

  // Пакет `codelab_process` (design.md change `add-client-process-tree-termination`,
  // D10): `dart:io` по назначению, поэтому его префикс в `webUnsafe`, а сам
  // пакет — лист графа без стороны.
  group('codelab_process (D10)', () {
    const processImport =
        "import 'package:codelab_process/codelab_process.dart';\n";

    List<String> scanRule(Directory tmp, String dir) {
      final rule = rules.firstWhere((r) => r.dir == dir);
      return scan(
        tmp.path,
        PackageRule(
          '.',
          forbidden: rule.forbidden,
          exclude: rule.exclude,
          sealExclude: rule.sealExclude,
        ),
      );
    }

    test('the main barrel of the transports does not import it, lib/src/io/ '
        'may', () {
      final tmp = Directory.systemTemp.createTempSync('guard_process_tr_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      writeLib(tmp, 'codelab_acp_transports.dart', processImport);
      writeLib(tmp, 'src/io/stdio_acp_transport.dart', processImport);

      final violations = scanRule(tmp, 'packages/dart/codelab_acp_transports');

      expect(violations, hasLength(1));
      expect(
        violations.single,
        endsWith(
          'lib/codelab_acp_transports.dart:1 -> '
          'package:codelab_process/codelab_process.dart',
        ),
      );
    });

    test('the client kit does not import it', () {
      final tmp = Directory.systemTemp.createTempSync('guard_process_kit_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      writeLib(tmp, 'src/connection/runner.dart', processImport);

      final violations = scanRule(tmp, 'packages/dart/codelab_client_core');

      expect(violations, hasLength(1));
      expect(violations.single, contains('package:codelab_process/'));
    });

    test('the web-safe agent packages and bridges do not import it', () {
      for (final dir in [
        'packages/dart/codelab_agent_core',
        'packages/dart/codelab_agent_acp',
        'packages/dart/codelab_agent_mcp',
        'packages/dart/codelab_client_acp',
      ]) {
        final tmp = Directory.systemTemp.createTempSync('guard_process_ws_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        writeLib(tmp, 'src/x.dart', processImport);

        expect(scanRule(tmp, dir), isNotEmpty, reason: dir);
      }
    });

    test('the IO packages may import it', () {
      for (final dir in [
        'packages/dart/codelab_client_io',
        'packages/dart/codelab_agent_io',
      ]) {
        final tmp = Directory.systemTemp.createTempSync('guard_process_io_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        writeLib(tmp, 'src/x.dart', processImport);

        expect(scanRule(tmp, dir), isEmpty, reason: dir);
      }
    });

    test('the package itself knows no side and no other package', () {
      final tmp = Directory.systemTemp.createTempSync('guard_process_leaf_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      writeLib(
        tmp,
        'src/a.dart',
        "import 'package:codelab_client_acp/codelab_client_acp.dart';\n"
            "import 'package:codelab_agent_core/codelab_agent_core.dart';\n"
            "import 'package:flutter/widgets.dart';\n"
            // Самоимпорт тоже запрещён: внутри `lib/` импорты относительные.
            "import 'package:codelab_process/codelab_process.dart';\n"
            "import 'dart:io';\n",
      );

      final violations = scanRule(tmp, 'packages/dart/codelab_process');

      // `dart:io` пакету разрешён: он завершает процессы.
      expect(violations, hasLength(4));
      expect(violations, isNot(contains(contains('dart:io'))));
    });
  });
}
