// Охват CI по затронутому (AGENTS.md §21, «Проверка перед pull request»;
// docs/architecture/testing.md §74). Логика лежит в корневом
// `tool/ci/ci_scope.dart`: её запускает лёгкий джоб `scope` в GitHub CI на
// SDK из `setup-dart`, без `pub get`, поэтому у неё нет зависимостей, а тест —
// здесь, в пакете сторожей monorepo.

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../../tool/ci/ci_scope.dart';
import 'support/repo_root.dart';
import 'support/workflow_lines.dart';

/// Граф для тестов: имена как у настоящих пакетов, зависимости — упрощённые.
final _graph = [
  WorkspacePackage(
    'codelab_acp_protocol',
    'packages/dart/codelab_acp_protocol',
  ),
  WorkspacePackage('codelab_acp_testing', 'packages/dart/codelab_acp_testing', {
    'codelab_acp_protocol',
  }),
  WorkspacePackage('codelab_client_acp', 'packages/dart/codelab_client_acp', {
    'codelab_acp_protocol',
    'codelab_acp_testing',
  }),
  WorkspacePackage('codelab_agent_core', 'packages/dart/codelab_agent_core', {
    'codelab_util',
  }),
  WorkspacePackage('codelab_util', 'packages/dart/codelab_util'),
  WorkspacePackage('codelab_agent_io', 'packages/dart/codelab_agent_io', {
    'codelab_agent_core',
  }),
  WorkspacePackage('codelab_setup', 'packages/dart/codelab_setup', {
    'codelab_agent_core',
    'codelab_agent_io',
  }),
  WorkspacePackage('codelab_agent_acp', 'packages/dart/codelab_agent_acp', {
    'codelab_acp_protocol',
    'codelab_agent_core',
  }),
  WorkspacePackage('codelab_agent', 'apps/codelab_agent', {
    'codelab_agent_acp',
  }),
  WorkspacePackage('codelab_embedded', 'packages/dart/codelab_embedded', {
    'codelab_agent_acp',
  }),
  WorkspacePackage('codelab_cli', 'apps/codelab_cli', {
    'codelab_client_acp',
    'codelab_embedded',
  }),
  WorkspacePackage('codelab_ui', 'packages/flutter/codelab_ui'),
  WorkspacePackage('codelab_desktop', 'apps/codelab_desktop', {
    'codelab_ui',
    'codelab_client_acp',
  }),
];

CiScope _scope(List<String> files, {String? fullReason}) =>
    ciScope(packages: _graph, changedFiles: files, fullReason: fullReason);

Map<String, CiJob> _byName(CiScope scope) => {
  for (final job in scope.jobs) job.job: job,
};

void main() {
  test('documentation only needs no code jobs', () {
    final scope = _scope([
      'docs/architecture/testing.md',
      'openspec/changes/x/tasks.md',
      '.claude/commands/check.md',
      'apps/codelab_cli/AGENTS.md',
      'README.md',
    ]);

    expect(scope.full, isFalse);
    expect(scope.jobs, isEmpty);
  });

  test('Правка только матрицы: изменение agent-parity-goals.md даёт джоб '
      'guard (change switch-default-agent-to-dart, D7)', () {
    // Разбор матрицы (D2) ломается от правки таблицы, поэтому pull request,
    // который меняет только её, обязан прогнать сторож, а не ждать ночи.
    final scope = _scope(['docs/architecture/proposals/agent-parity-goals.md']);

    expect(scope.full, isFalse);
    expect(scope.jobs.map((j) => j.job), ['guard']);
    expect(_byName(scope)['guard']!.scripts, 'guard');
  });

  test('матрица рядом с другой документацией по-прежнему даёт guard', () {
    final scope = _scope([
      'docs/architecture/testing.md',
      'docs/architecture/proposals/agent-parity-goals.md',
      'openspec/changes/x/tasks.md',
    ]);

    expect(scope.full, isFalse);
    expect(scope.jobs.map((j) => j.job), ['guard']);
  });

  // Версия выпуска (change harden-ci-and-add-release-pipeline, D11;
  // release-pipeline «Правка CHANGELOG или новости запускает сторож»).
  // `release_version_test.dart` читает `CHANGELOG.md` и новость выпуска как
  // инвариант каждого коммита, поэтому pull request, который меняет только их,
  // обязан прогнать `guard`, а не ждать полного прогона после merge.
  test('Правка CHANGELOG.md даёт джоб guard без остальных Dart-джобов', () {
    final scope = _scope(['CHANGELOG.md']);

    expect(scope.full, isFalse);
    expect(scope.jobs.map((j) => j.job), ['guard']);
    expect(_byName(scope)['guard']!.scripts, 'guard');
    expect(scope.site, isFalse);
  });

  test('Правка новости выпуска даёт джоб guard и site=true', () {
    final scope = _scope(['site/src/content/news/0.2.0.md']);

    expect(scope.full, isFalse);
    expect(scope.jobs.map((j) => j.job), ['guard']);
    expect(_byName(scope)['guard']!.scripts, 'guard');
    expect(scope.site, isTrue);
  });

  test('CHANGELOG.md пакета, как прежде, не даёт джобов', () {
    // Правило D11 относится к корневому журналу выпусков; журналы пакетов
    // остаются документацией (testing-quality «Только документация»).
    final scope = _scope(['packages/dart/codelab_util/CHANGELOG.md']);

    expect(scope.full, isFalse);
    expect(scope.jobs, isEmpty);
  });

  test('другой документ из docs/proposals по-прежнему не даёт джобов', () {
    final scope = _scope(['docs/architecture/proposals/delivery-roadmap.md']);

    expect(scope.full, isFalse);
    expect(scope.jobs, isEmpty);
  });

  test('a file outside the packages runs everything unscoped', () {
    for (final file in [
      'pubspec.lock',
      'pubspec.yaml',
      'analysis_options.yaml',
      '.github/workflows/ci.yml',
      'tool/ci/ci_scope.dart',
    ]) {
      final scope = _scope([file]);

      expect(scope.full, isTrue, reason: file);
      expect(scope.reason, contains(file));
      expect(
        scope.jobs.map((j) => j.job),
        fullJobs.map((j) => j.job),
        reason: file,
      );
      expect(scope.jobs.every((j) => j.packages == null), isTrue);
    }
  });

  test('an explicit full reason runs everything', () {
    final scope = _scope(['docs/x.md'], fullReason: 'push to develop');

    expect(scope.full, isTrue);
    expect(scope.reason, 'push to develop');
    expect(scope.jobs, hasLength(fullJobs.length));
  });

  test('a package change scopes analyze and test to it and its dependents', () {
    final scope = _scope(['packages/flutter/codelab_ui/lib/src/button.dart']);
    final jobs = _byName(scope);

    expect(scope.full, isFalse);
    expect(scope.changed, {'codelab_ui'});
    expect(scope.affected, {'codelab_ui', 'codelab_desktop'});
    expect(jobs.keys, ['format', 'analyze', 'test', 'guard']);
    expect(jobs['analyze']!.scripts, 'analyze:packages');
    expect(jobs['analyze']!.packages, 'codelab_desktop,codelab_ui');
    expect(jobs['test']!.packages, 'codelab_desktop,codelab_ui');
    expect(jobs['format']!.packages, isNull);
    expect(jobs['guard']!.scripts, 'guard');
  });

  test('dependents are transitive, dev dependencies included', () {
    final scope = _scope(['packages/dart/codelab_acp_protocol/lib/a.dart']);

    expect(scope.affected, {
      'codelab_acp_protocol',
      'codelab_acp_testing',
      'codelab_client_acp',
      'codelab_agent_acp',
      'codelab_agent',
      'codelab_embedded',
      'codelab_cli',
      'codelab_desktop',
    });
  });

  test('conformance runs only the corpora of the affected ACP layers', () {
    final client = _byName(
      _scope(['packages/dart/codelab_client_acp/lib/a.dart']),
    );
    final protocol = _byName(
      _scope(['packages/dart/codelab_acp_protocol/lib/a.dart']),
    );

    // Корпус против встроенного агента играет CLI: он затронут и клиентским
    // слоем, и мостом `codelab_embedded` (change `add-embedded-agent-mode`).
    expect(
      client['conformance']!.scripts,
      'conformance:client conformance:embedded',
    );
    expect(
      protocol['conformance']!.scripts,
      'protocol-conformance conformance:client conformance:agent '
      'conformance:embedded',
    );
    expect(_byName(_scope(['apps/codelab_desktop/lib/a.dart'])), {
      'format': anything,
      'analyze': anything,
      'test': anything,
      'guard': anything,
    });
  });

  test('the CLI e2e runs when the CLI or the agent binary is affected', () {
    expect(
      _byName(_scope(['packages/dart/codelab_client_acp/lib/a.dart'])).keys,
      contains('e2e-cli-dart'),
    );
    expect(
      _byName(_scope(['packages/dart/codelab_agent_core/lib/a.dart'])).keys,
      contains('e2e-cli-dart'),
    );
    expect(
      _byName(_scope(['packages/flutter/codelab_ui/lib/a.dart'])).keys,
      isNot(contains('e2e-cli-dart')),
    );
  });

  test('the embedded CLI e2e and corpus run when the CLI or the embedded '
      'agent is affected', () {
    for (final file in [
      'apps/codelab_cli/lib/a.dart',
      'packages/dart/codelab_embedded/lib/a.dart',
      'packages/dart/codelab_agent_acp/lib/a.dart',
    ]) {
      final jobs = _byName(_scope([file]));

      expect(jobs.keys, contains('e2e-cli-embedded'), reason: file);
      expect(jobs['e2e-cli-embedded']!.scripts, 'test:e2e:cli:embedded');
      expect(jobs['conformance']!.scripts, contains('conformance:embedded'));
    }
    expect(
      _byName(_scope(['apps/codelab_desktop/lib/a.dart'])).keys,
      isNot(contains('e2e-cli-embedded')),
    );
  });

  test('the full run has the embedded jobs of the check script', () {
    final jobs = {for (final job in fullJobs) job.job: job};

    expect(jobs['e2e-cli-embedded']!.scripts, 'test:e2e:cli:embedded');
    expect(jobs['conformance']!.scripts, contains('conformance:embedded'));
  });

  test('the agent core adds prompts:check and web-compile, so does any of '
      'its dependencies', () {
    final core = _byName(
      _scope(['packages/dart/codelab_agent_core/prompts/system.md']),
    );
    final dependency = _byName(
      _scope(['packages/dart/codelab_util/lib/a.dart']),
    );

    expect(core['guard']!.scripts, 'guard prompts:check');
    expect(core.keys, contains('web-compile'));
    expect(dependency.keys, contains('web-compile'));
    expect(dependency['guard']!.scripts, 'guard');
  });

  test('web-compile runs when any web-smoke package or its dependency '
      'changes: the embedded agent and the setup bridge too', () {
    for (final file in [
      'packages/dart/codelab_embedded/lib/a.dart',
      'packages/dart/codelab_setup/lib/a.dart',
      // Зависимость только моста встроенного агента, не ядра.
      'packages/dart/codelab_agent_acp/lib/a.dart',
      // Зависимость только моста настроек, не ядра.
      'packages/dart/codelab_agent_io/lib/a.dart',
    ]) {
      final jobs = _byName(_scope([file]));

      expect(jobs.keys, contains('web-compile'), reason: file);
      expect(jobs['guard']!.scripts, 'guard', reason: file);
    }
  });

  test('web-compile does not run for a package no web-smoke entry point '
      'compiles', () {
    for (final file in [
      'apps/codelab_cli/lib/a.dart',
      'apps/codelab_agent/bin/a.dart',
      'packages/flutter/codelab_ui/lib/a.dart',
    ]) {
      expect(
        _byName(_scope([file])).keys,
        isNot(contains('web-compile')),
        reason: file,
      );
    }
  });

  test('web-compile follows only what the entry points compile: dev '
      'dependencies of the web-smoke packages themselves, not of their '
      'dependencies', () {
    final packages = readWorkspace(repoRoot());
    bool web(String dir) => ciScope(
      packages: packages,
      changedFiles: ['$dir/lib/a.dart'],
    ).jobs.any((job) => job.job == 'web-compile');

    // dev-зависимость codelab_embedded: её импортирует точка входа и замер.
    expect(web('packages/dart/codelab_client_core'), isTrue);
    // dev-зависимость только codelab_agent_acp и клиентских пакетов.
    expect(web('packages/dart/codelab_acp_testing'), isFalse);
    expect(web('packages/dart/codelab_client_io'), isFalse);
    expect(web('packages/dart/codelab_agent_mcp'), isTrue);
  });

  test('web-smoke packages match the entry points the web-compile script '
      'compiles', () {
    final root = repoRoot();
    final onDisk = {
      for (final pkg in readWorkspace(root))
        if (File(
          p.join(root, pkg.dir, 'test', 'web_smoke', 'main.dart'),
        ).existsSync())
          pkg.name,
    };
    final pubspec = File(p.join(root, 'pubspec.yaml')).readAsStringSync();
    // Только строки после `run:` скрипта: путь из `description:` не
    // доказывает, что точка компилируется.
    final script = RegExp(
      r'^    web-compile:\n(?:      (?!run:).*\n)*      run: >-\n((?:        .*\n|\n)+)',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(
      script,
      isNotNull,
      reason: 'web-compile script with a folded run: not found in pubspec.yaml',
    );
    final compiled = {
      for (final match in RegExp(
        r'packages/dart/(\w+)/test/web_smoke/main\.dart',
      ).allMatches(script![1]!))
        match[1]!,
    };

    expect(webSmokePackages, onDisk);
    expect(webSmokePackages, compiled);
  });

  test('l10n:check runs when a catalog or generated localization code of '
      'the app or the kit changes (change add-desktop-localization, D3)', () {
    for (final file in [
      'apps/codelab_desktop/lib/l10n/app_en.arb',
      'apps/codelab_desktop/lib/l10n/app_ru.arb',
      'apps/codelab_desktop/l10n.yaml',
      'apps/codelab_desktop/lib/l10n/app_localizations_ru.dart',
      'packages/flutter/codelab_ui/lib/src/l10n/codelab_ui_en.arb',
      'packages/flutter/codelab_ui/l10n.yaml',
      // `generate`, `flutter_localizations` и `intl` задают генерацию.
      'apps/codelab_desktop/pubspec.yaml',
      'packages/flutter/codelab_ui/pubspec.yaml',
      'packages/flutter/codelab_ui/lib/src/l10n/codelab_localizations.dart',
    ]) {
      final jobs = _byName(_scope([file]));

      expect(jobs['l10n']?.scripts, 'l10n:check', reason: file);
    }
  });

  test('l10n:check does not run for ordinary code', () {
    expect(
      _byName(_scope(['apps/codelab_desktop/lib/a.dart'])).keys,
      isNot(contains('l10n')),
    );
    expect(
      _byName(_scope(['packages/dart/codelab_acp_protocol/lib/a.dart'])).keys,
      isNot(contains('l10n')),
    );
  });

  test('a change of the l10n:check script runs everything with l10n:check', () {
    final scope = _scope(['tool/l10n_check.dart']);

    expect(scope.full, isTrue);
    expect(_byName(scope)['l10n']?.scripts, 'l10n:check');
  });

  test('the full run has the l10n job of the check script', () {
    expect(
      {for (final job in fullJobs) job.job: job}['l10n']?.scripts,
      'l10n:check',
    );
  });

  // Второе измерение охвата — джоб сайта (change add-astro-site, D13;
  // project-site «Проверка сайта в CI»). Признак `site` не меняет
  // Dart-матрицу: те же файлы дают те же джобы, что и до change.
  group('site (add-astro-site, D13)', () {
    List<Map<String, String>> matrix(CiScope scope) => [
      for (final job in scope.jobs) job.toJson(),
    ];

    test('только файлы site/ запускают сайт без Dart-джобов: они не '
        '«вне пакетов»', () {
      for (final files in [
        ['site/src/pages/index.astro'],
        ['site/.nvmrc'],
        ['site/package-lock.json'],
      ]) {
        final scope = _scope(files);

        expect(scope.site, isTrue, reason: '$files');
        expect(scope.full, isFalse, reason: '$files');
        expect(scope.jobs, isEmpty, reason: '$files');
      }
    });

    test('опубликованная документация docs/ запускает сайт без '
        'Dart-джобов', () {
      final scope = _scope(['docs/user/configuration.md']);

      expect(scope.site, isTrue);
      expect(scope.full, isFalse);
      expect(scope.jobs, isEmpty);
    });

    test('doc/ приложения запускает сайт, а Dart-матрица прежняя — '
        'это файл пакета codelab_cli', () {
      final scope = _scope(['apps/codelab_cli/doc/user-guide.md']);
      // Та же матрица, что у правки кода того же пакета: классификация
      // `apps/*/doc/**` для Dart-джобов не меняется.
      final code = _scope(['apps/codelab_cli/lib/a.dart']);

      expect(scope.site, isTrue);
      expect(scope.full, isFalse);
      expect(scope.changed, {'codelab_cli'});
      expect(matrix(scope), matrix(code));
      expect(matrix(scope), isNotEmpty);
    });

    test('README.md пакета запускает сайт без Dart-джобов', () {
      final scope = _scope(['packages/dart/codelab_setup/README.md']);

      expect(scope.site, isTrue);
      expect(scope.full, isFalse);
      expect(scope.jobs, isEmpty);
    });

    test('README.md приложения запускает сайт без Dart-джобов: это '
        'документация, а не файл кода приложения', () {
      final scope = _scope(['apps/codelab_cli/README.md']);

      expect(scope.site, isTrue);
      expect(scope.full, isFalse);
      expect(scope.changed, isEmpty);
      expect(scope.jobs, isEmpty);
    });

    test('код пакета без документации не запускает сайт, матрица '
        'прежняя', () {
      final scope = _scope([
        'packages/dart/codelab_agent_core/lib/src/loop.dart',
      ]);
      final jobs = _byName(scope);

      expect(scope.site, isFalse);
      expect(scope.full, isFalse);
      expect(jobs.keys, [
        'format',
        'analyze',
        'test',
        'conformance',
        'guard',
        'web-compile',
        'e2e-cli-dart',
        'e2e-cli-embedded',
      ]);
      expect(jobs['guard']!.scripts, 'guard prompts:check');
    });

    test('openspec/ запускает сайт без Dart-джобов, в том числе перенос '
        'change в архив (D13, ответ на Q6)', () {
      for (final files in [
        ['openspec/specs/x/spec.md'],
        [
          'openspec/changes/add-x/proposal.md',
          'openspec/changes/archive/2026-11-18-add-x/proposal.md',
        ],
      ]) {
        final scope = _scope(files);

        expect(scope.site, isTrue, reason: '$files');
        expect(scope.full, isFalse, reason: '$files');
        expect(scope.jobs, isEmpty, reason: '$files');
      }
    });

    test('.claude/ не запускает ни сайт, ни Dart-джобы (CHANGELOG.md — '
        'отдельно: он запускает guard, см. release-pipeline)', () {
      for (final file in ['.claude/agents/x.md']) {
        final scope = _scope([file]);

        expect(scope.site, isFalse, reason: file);
        expect(scope.full, isFalse, reason: file);
        expect(scope.jobs, isEmpty, reason: file);
      }
    });

    // Источники строк витрины (change redesign-site-showcase, D6; project-site
    // «Проверка сайта в CI»). Список файлов здесь повторяет `scopePatterns` в
    // `site/test/ci-scope-sync.test.ts`: правка одного списка без другого
    // ломает тот или другой тест.
    test('каталог локализации запускает сайт, а Dart-матрица прежняя '
        '(redesign-site-showcase, D6)', () {
      for (final file in [
        'packages/flutter/codelab_ui/lib/src/l10n/codelab_ui_ru.arb',
        'apps/codelab_desktop/lib/l10n/app_ru.arb',
      ]) {
        final scope = _scope([file]);
        final owner = file.startsWith('apps/')
            ? 'codelab_desktop'
            : 'codelab_ui';

        expect(scope.site, isTrue, reason: file);
        expect(scope.full, isFalse, reason: file);
        expect(scope.changed, {owner}, reason: file);
        expect(_byName(scope)['l10n']?.scripts, 'l10n:check', reason: file);
      }
    });

    test('бренд docs/design/brand/ запускает сайт без Dart-джобов '
        '(redesign-site-showcase, D6)', () {
      final scope = _scope(['docs/design/brand/codelab-logo.svg']);

      expect(scope.site, isTrue);
      expect(scope.full, isFalse);
      expect(scope.jobs, isEmpty);
    });

    test('виджет codelab_ui вне каталога локализации не запускает сайт '
        '(redesign-site-showcase, D6)', () {
      final scope = _scope([
        'packages/flutter/codelab_ui/lib/src/widgets/x.dart',
      ]);

      expect(scope.site, isFalse);
      expect(scope.full, isFalse);
    });

    test('остальные файлы локализации пакетов не запускают сайт '
        '(redesign-site-showcase, D6; project-site «Проверка сайта в CI»)', () {
      // `pubspec.yaml` и `l10n.yaml` не служат источниками строк витрины:
      // с ними джоб `site` шёл бы на каждую правку зависимостей этих пакетов.
      for (final file in [
        'packages/flutter/codelab_ui/pubspec.yaml',
        'apps/codelab_desktop/l10n.yaml',
      ]) {
        final scope = _scope([file]);

        expect(scope.site, isFalse, reason: file);
        expect(scope.full, isFalse, reason: file);
      }
    });

    test('полный прогон всегда включает сайт', () {
      final explicit = _scope(['docs/x.md'], fullReason: 'push to develop');
      final outside = _scope(['.github/workflows/ci.yml']);

      for (final scope in [explicit, outside]) {
        expect(scope.full, isTrue);
        expect(scope.site, isTrue);
        expect(scope.jobs.map((j) => j.job), fullJobs.map((j) => j.job));
      }
    });
  });

  test('a package pubspec lists workspace dependencies only', () {
    final package = WorkspacePackage.fromPubspec(
      'apps/codelab_cli',
      '''
name: codelab_cli
resolution: workspace

dependencies:
  args: ^2.7.0
  codelab_client_core: any
  # comment
  codelab_acp_testing:

dev_dependencies:
  codelab_architecture_tests: any
  test: ^1.26.3

flutter:
  codelab_ui: not-a-dependency
''',
      workspace: {
        'codelab_client_core',
        'codelab_acp_testing',
        'codelab_architecture_tests',
        'codelab_ui',
      },
    );

    expect(package.name, 'codelab_cli');
    expect(package.dependencies, {
      'codelab_client_core',
      'codelab_acp_testing',
      'codelab_architecture_tests',
    });
    expect(package.runtimeDependencies, {
      'codelab_client_core',
      'codelab_acp_testing',
    });
  });

  test('the real workspace parses into a graph with known edges', () {
    final packages = readWorkspace(repoRoot());
    final byName = {for (final pkg in packages) pkg.name: pkg};

    expect(byName.keys, containsAll(['codelab_cli', 'codelab_desktop']));
    expect(
      byName['codelab_cli']!.dependencies,
      contains('codelab_client_core'),
    );
    expect(
      Directory(p.join(repoRoot(), byName['codelab_ui']!.dir)).existsSync(),
      isTrue,
    );
  });

  // Требование «Проверки workspace», сценарий «Полный прогон CI совпадает с
  // check» (change align-cross-cutting-specs, задача 3.1).
  test('Полный прогон CI совпадает с check', () {
    final lines = File(p.join(repoRoot(), 'pubspec.yaml')).readAsLinesSync();
    // Строковый разбор без пакета yaml: блок `    check:` секции melos,
    // внутри него `steps:` и элементы списка `- шаг`.
    final checkAt = lines.indexOf('    check:');
    expect(checkAt, isNonNegative, reason: 'скрипт check не найден');
    final stepsAt = lines.indexOf('      steps:', checkAt);
    expect(stepsAt, greaterThan(checkAt));
    final steps = <String>{};
    for (var i = stepsAt + 1; i < lines.length; i++) {
      final match = RegExp(r'^\s+-\s+(\S+)\s*$').firstMatch(lines[i]);
      if (match == null) break;
      steps.add(match.group(1)!);
    }
    expect(steps, isNotEmpty);

    final ciScripts = {for (final job in fullJobs) ...job.scripts.split(' ')};
    expect(ciScripts, steps);
    expect(
      ciScripts.where(
        (s) =>
            s.startsWith('test:e2e:app:') || s == 'test:e2e:cli:python-agent',
      ),
      isEmpty,
    );
  });

  // Требование «Непрерывная интеграция», сценарий «macOS-джобы только в
  // приёмке app» (add-macos-e2e-ci, D7, задача 1.1; ранее «Джобов на macOS
  // нет», задача 3.3).
  // Расширено changes harden-ci-and-add-release-pipeline (D15, задача 2.6):
  // macOS-раннеры допустимы и в release.yml (подпись и нотаризация идут на
  // macos-15, D8/D12); ci.yml и остальные workflow по-прежнему без macOS.
  test('macOS-хосты только в приёмке app и в выпуске', () {
    final ci = WorkflowLines.read(
      File(p.join(repoRoot(), '.github', 'workflows', 'ci.yml')),
    );
    final runsOn = ci.runsOn.where((v) => v.isNotEmpty).toList();
    expect(
      runsOn.every((v) => v == 'ubuntu-latest'),
      isTrue,
      reason: '$runsOn',
    );

    // Джобы — ключи с отступом в два пробела внутри секции `jobs:`.
    final jobs = ci.jobs.map((j) => j.id).toSet();
    expect(jobs, containsAll(['scope', 'checks', 'site', 'parity', 'ci']));
    expect(runsOn.length, greaterThanOrEqualTo(5));

    // Любой другой workflow репозитория: macOS-джобов нет (change
    // add-windows-e2e-ci, D7; add-macos-e2e-ci, D7). Приёмки app живут в
    // отдельных файлах, а не в ci.yml; macOS допустим только в
    // app-e2e-macos.yml и release.yml.
    final workflows = Directory(p.join(repoRoot(), '.github', 'workflows'))
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.yml') || f.path.endsWith('.yaml'));
    expect(workflows, isNotEmpty);
    for (final file in workflows) {
      if (const {
        'app-e2e-macos.yml',
        'release.yml',
      }.contains(p.basename(file.path))) {
        continue;
      }
      for (final value in WorkflowLines.read(file).runsOn) {
        expect(
          value.toLowerCase(),
          isNot(contains('macos')),
          reason: '${p.basename(file.path)}: runs-on: $value',
        );
      }
    }
  });

  // Требование «Приёмка приложения на Windows в CI», сценарий «Pull request в
  // develop не запускает Windows-приёмку» (add-windows-e2e-ci, D7, задача 1.2).
  test('Windows-приёмка не идёт на pull request в develop', () {
    final file = File(
      p.join(repoRoot(), '.github', 'workflows', 'app-e2e-windows.yml'),
    );
    expect(file.existsSync(), isTrue, reason: 'workflow не найден: $file');
    final workflow = WorkflowLines.read(file);
    final lines = workflow.lines;
    final events = workflow.events;
    expect(events, contains('workflow_dispatch'));
    expect(events, isNot(contains('push')));
    expect(events, isNot(contains('schedule')));
    expect(events.difference({'workflow_dispatch', 'pull_request'}), isEmpty);
    // Шаг 2 D6 (задача 5.1): pull_request в master обязателен — приёмка
    // выпуска; переходное состояние (только workflow_dispatch) закончено.
    expect(
      events,
      contains('pull_request'),
      reason: 'приёмка выпуска: pull_request в master обязателен (D6, 5.1)',
    );
    expect(workflow.onBranches, ['branches: [master]']);

    final runsOn = workflow.runsOn;
    expect(runsOn, isNotEmpty);
    expect(
      runsOn.every((v) => v == 'windows-latest'),
      isTrue,
      reason: '$runsOn',
    );
    expect(
      lines.any(
        (l) => l.contains('tool/e2e/ci_run_app_e2e.sh test:e2e:app:windows'),
      ),
      isTrue,
      reason: 'шаг приёмки должен идти через ci_run_app_e2e.sh',
    );
  });

  // Критерий полной приёмки D2 (add-linux-e2e-ci) один на три ОС: macOS и
  // Windows проверяли только `^FAILED`, и прогон, оборванный до сводки, был
  // зелёным. Скрипт вызывают все три workflow приёмки.
  test('Общий скрипт приёмки app проверяет сводку раннера', () {
    final script = File(p.join(repoRoot(), 'tool', 'e2e', 'ci_run_app_e2e.sh'));
    expect(script.existsSync(), isTrue, reason: 'нет $script');
    final code = script
        .readAsLinesSync()
        .where((l) => !l.trimLeft().startsWith('#'))
        .join('\n');
    for (final needle in [
      '== Summary',
      '^FAILED integration_test/',
      '^SKIPPED integration_test/',
      '^PASSED integration_test/',
      'exit "\$rc"',
    ]) {
      expect(code, contains(needle), reason: 'в скрипте нет `$needle`');
    }
    for (final name in [
      'app-e2e-windows.yml',
      'app-e2e-macos.yml',
      'app-e2e-linux.yml',
    ]) {
      final workflow = File(p.join(repoRoot(), '.github', 'workflows', name));
      expect(
        workflow.readAsStringSync(),
        contains('tool/e2e/ci_run_app_e2e.sh'),
        reason: '$name не использует общий скрипт',
      );
    }
  });

  // Требование «Приёмка приложения на macOS в CI», сценарий «Pull request в
  // develop не запускает macOS-приёмку» (add-macos-e2e-ci, D7, задача 1.4).
  // Красный, пока нет app-e2e-macos.yml (задача 3.1).
  test('macOS-приёмка не идёт на pull request в develop', () {
    final file = File(
      p.join(repoRoot(), '.github', 'workflows', 'app-e2e-macos.yml'),
    );
    expect(file.existsSync(), isTrue, reason: 'workflow не найден: $file');
    final workflow = WorkflowLines.read(file);
    // Строки-комментарии YAML не считаются шагами и проверками.
    final code = workflow.lines.where((l) => !l.trimLeft().startsWith('#'));
    final events = workflow.events;
    expect(events, contains('workflow_dispatch'));
    expect(events, isNot(contains('push')));
    expect(events, isNot(contains('schedule')));
    expect(events.difference({'workflow_dispatch', 'pull_request'}), isEmpty);
    if (events.contains('pull_request')) {
      expect(workflow.onBranches, ['branches: [master]']);
    }

    final runsOn = workflow.runsOn;
    expect(runsOn, isNotEmpty);
    expect(
      runsOn.every((v) => v.startsWith('macos-')),
      isTrue,
      reason: '$runsOn',
    );
    expect(
      code.any((l) => l.contains('test:e2e:app:macos')),
      isTrue,
      reason: 'шаг test:e2e:app:macos не найден',
    );
    // Второй рубеж D2: критерий сводки проверяет общий скрипт (см. тест
    // «Общий скрипт приёмки app проверяет сводку раннера»).
    expect(
      code.any(
        (l) => l.contains('tool/e2e/ci_run_app_e2e.sh test:e2e:app:macos'),
      ),
      isTrue,
      reason: 'шаг приёмки должен идти через ci_run_app_e2e.sh',
    );
    // D2, D4: токен только на чтение и ни одного секрета; условие включения
    // на pull request в master (задача 5.1) — workflow не получает прав записи.
    expect(
      code.any((l) => l.trim() == 'contents: read'),
      isTrue,
      reason: 'permissions: contents: read не найдено',
    );
    expect(
      code.any((l) => l.contains('secrets.')),
      isFalse,
      reason: 'macOS-приёмка не получает секретов (D2, D4)',
    );
  });

  // Требование «Непрерывная интеграция», сценарий «Приёмка app только в своих
  // workflow» (add-linux-e2e-ci, D8, задача 1.1). Тест-ограничитель: зелёный
  // сразу; красный путь — временные строки в ci.yml и в actions/prepare.
  //
  // Почему признак по содержимому, а не по `runs-on`: Linux-приёмка и ci.yml
  // идут на одном `ubuntu-latest`, поэтому ОС в `runs-on` её не отличает, а
  // «Полный прогон CI совпадает с check» видит только скрипты `fullJobs`, но
  // не прямой шаг `flutter test … -d linux` в ci.yml. Composite actions
  // читаются без исключений: `uses: ./.github/actions/<имя>` исполняет их
  // строки как свои, и вынесенный в action прогон обошёл бы тест.
  test('Приёмка app только в своих workflow', () {
    const ownWorkflows = {
      'app-e2e-windows.yml',
      'app-e2e-macos.yml',
      'app-e2e-linux.yml',
      // add-windows-arm64-release, D10, D15; сценарий «arm64-приёмка в своём
      // workflow».
      'app-e2e-windows-arm64.yml',
    };
    // Исключение действует только для существующего файла с признаком
    // приёмки: опечатка в перечне или пустой workflow не должны молча
    // выводить имя из-под проверки.
    for (final name in ownWorkflows) {
      final own = File(p.join(repoRoot(), '.github', 'workflows', name));
      expect(own.existsSync(), isTrue, reason: 'нет workflow $name');
      expect(
        own.readAsStringSync(),
        contains('test:e2e:app:'),
        reason: '$name не запускает приёмку app',
      );
    }
    final github = Directory(p.join(repoRoot(), '.github'));
    final files = <File>[
      for (final f in Directory(
        p.join(github.path, 'workflows'),
      ).listSync().whereType<File>())
        if ((f.path.endsWith('.yml') || f.path.endsWith('.yaml')) &&
            !ownWorkflows.contains(p.basename(f.path)))
          f,
      for (final f in Directory(
        p.join(github.path, 'actions'),
      ).listSync(recursive: true).whereType<File>())
        if (p.basename(f.path) == 'action.yml' ||
            p.basename(f.path) == 'action.yaml')
          f,
    ];
    expect(
      files.map((f) => p.basename(f.path)),
      containsAll(['ci.yml', 'action.yml']),
    );

    final forbidden = <RegExp>[
      RegExp(r'test:e2e:app:', caseSensitive: false),
      RegExp(r'run_app_e2e\.dart', caseSensitive: false),
      // `xvfb-run` перекрыт шаблоном `xvfb`; строка оставлена ради
      // читаемости перечня задачи 1.1, а не для охвата.
      RegExp('xvfb-run', caseSensitive: false),
      RegExp('xvfb', caseSensitive: false),
      RegExp(
        r'integration_test/.*-d\s+(linux|macos|windows)',
        caseSensitive: false,
      ),
      RegExp(
        r'-d\s+(linux|macos|windows).*integration_test/',
        caseSensitive: false,
      ),
      RegExp(r'flutter test .* -d ', caseSensitive: false),
    ];
    final violations = <String>[];
    for (final file in files) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].trimLeft().startsWith('#')) continue;
        for (final pattern in forbidden) {
          if (pattern.hasMatch(lines[i])) {
            violations.add(
              '${p.relative(file.path, from: repoRoot())}:${i + 1}: '
              '${lines[i].trim()}',
            );
            break;
          }
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: 'приёмка app вне app-e2e-*.yml (AGENTS.md §21): $violations',
    );
  });

  group('Linux-приёмка (D3, Q4)', () {
    final job = WorkflowLines.read(
      File(p.join(repoRoot(), '.github', 'workflows', 'app-e2e-linux.yml')),
    ).jobs.single;

    test('лимит равен удвоенной длительности с округлением вверх', () {
      // Самый долгий из первых двух успешных прогонов занял 23 мин 13 с.
      expect(job.scalar('timeout-minutes'), '47');
    });

    test('перед тестами отвечает Xvfb именно с сохранённым PID', () async {
      final steps = job.steps;
      final check = steps.singleWhere(
        (s) => s.text('name') == 'Check virtual display before tests',
      );
      final tests = steps.singleWhere(
        (s) => s.text('run')?.contains('test:e2e:app:linux') ?? false,
      );
      expect(check.line, lessThan(tests.line));
      // WorkflowStep.text склеивает строки, а Bash нужны границы команд.
      final script = check.body
          .skipWhile((line) => !line.trimLeft().startsWith('run:'))
          .join('\n')
          .replaceFirst(RegExp(r'^\s*run:\s*\|?'), '');
      const server = '42 Xvfb :99 -screen 0 1920x1080x24';
      for (final (pid, processes, display, ok) in [
        ('42', '17 Xvfb :98\n$server', 0, true),
        ('42', '142 Xvfb :42\n420 Xvfb :99', 0, false),
        ('42', '', 0, false),
        ('', server, 0, false),
        ('42', server, 1, false),
      ]) {
        final result = await Process.run(
          '/bin/bash',
          [
            '-eo',
            'pipefail',
            '-c',
            r'''
xdpyinfo() { return "$DISPLAY_RC"; }
# При сбое xdpyinfo именно явный exit 1 должен определять код шага.
cat() { [[ "$#" == 1 && "$1" == "$RUNNER_TEMP/xvfb.log" ]] || return 2; }
pgrep() {
  [[ "$*" == "-a -x Xvfb" && -n "$PROCESSES" ]] || return 1
  printf '%s\n' "$PROCESSES"
}
''' +
                script,
          ],
          includeParentEnvironment: false,
          environment: {
            'PATH': '/usr/bin:/bin',
            'RUNNER_TEMP': '/runner-temp',
            'XVFB_PID': pid,
            'PROCESSES': processes,
            'DISPLAY_RC': '$display',
          },
        );
        final reason = 'pid=$pid, процессы=$processes, xdpyinfo=$display';
        expect(result.exitCode, ok ? 0 : 1, reason: reason);
        if (!ok) expect(result.stdout, contains('::error::'), reason: reason);
      }
    }, skip: Platform.isWindows ? 'Нужен /bin/bash' : false);
  });

  // Требование «Приёмка приложения на Linux в CI», сценарий «Pull request в
  // develop не запускает Linux-приёмку» (add-linux-e2e-ci, D8, задача 1.3).
  //
  // Этап 3 D7 (задача 6.1): `pull_request: branches: [master]` обязателен —
  // переходное состояние (только `workflow_dispatch`) закончено после двух
  // зелёных прогонов. Что `xdpyinfo` печатает размер до прогона и сверяет его
  // с заданным, проверяет ревью workflow, а не сторож (D8).
  test('Linux-приёмка не идёт на pull request в develop', () {
    final file = File(
      p.join(repoRoot(), '.github', 'workflows', 'app-e2e-linux.yml'),
    );
    expect(file.existsSync(), isTrue, reason: 'workflow не найден: $file');
    final workflow = WorkflowLines.read(file);
    // Строки-комментарии YAML не считаются шагами и проверками.
    final code = workflow.lines
        .where((l) => !l.trimLeft().startsWith('#'))
        .toList();
    final events = workflow.events;
    expect(events, contains('workflow_dispatch'));
    expect(events, isNot(contains('push')));
    expect(events, isNot(contains('schedule')));
    expect(events.difference({'workflow_dispatch', 'pull_request'}), isEmpty);
    expect(
      events,
      contains('pull_request'),
      reason: 'приёмка выпуска: pull_request в master обязателен (D7, 6.1)',
    );
    expect(workflow.onBranches, ['branches: [master]']);

    final runsOn = workflow.runsOn;
    expect(runsOn, isNotEmpty);
    expect(
      runsOn.every((v) => v.startsWith('ubuntu-')),
      isTrue,
      reason: '$runsOn',
    );

    // Критерий полной приёмки D2 и явный экран D3 стерегутся целиком.
    for (final needle in [
      'test:e2e:app:linux',
      '-screen 0 ',
      'xdpyinfo',
      'tool/e2e/ci_run_app_e2e.sh test:e2e:app:linux',
    ]) {
      expect(
        code.any((l) => l.contains(needle)),
        isTrue,
        reason: 'в workflow нет `$needle`',
      );
    }

    // Права только на чтение, секретов джоб не получает.
    final permissionsAt = code.indexWhere((l) => l.trim() == 'permissions:');
    expect(permissionsAt, isNonNegative, reason: 'нет permissions:');
    expect(
      code
          .skip(permissionsAt + 1)
          .take(3)
          .any((l) => l.trim() == 'contents: read'),
      isTrue,
      reason: 'permissions: не содержит contents: read',
    );
    expect(
      code.where((l) => l.contains(r'${{ secrets.')),
      isEmpty,
      reason: 'секретов джоб не получает',
    );
  });

  // Требование `testing-quality` «Приёмка приложения на Windows arm64 в CI»,
  // сценарии «Pull request в develop не запускает arm64-приёмку» и «Приёмка
  // идёт arm64-сборкой» (add-windows-arm64-release, D10, D15, задача 8.1).
  //
  // Этап 3 (D10, задача 8.6): `pull_request: branches: [master]` обязателен
  // вместе с `workflow_dispatch` (форма без него больше не допускается).
  // Красный, пока нет app-e2e-windows-arm64.yml (задача 8.3). Что `Machine` собранного
  // `codelab_desktop.exe` равен `AA64`, проверяет шаг workflow на хосте; здесь
  // сторож лишь требует, чтобы такой шаг был.
  test('Windows arm64-приёмка не идёт на pull request в develop', () {
    final file = File(
      p.join(repoRoot(), '.github', 'workflows', 'app-e2e-windows-arm64.yml'),
    );
    expect(file.existsSync(), isTrue, reason: 'workflow не найден: $file');
    final workflow = WorkflowLines.read(file);
    // Строки-комментарии YAML не считаются шагами и проверками.
    final code = workflow.lines
        .where((l) => !l.trimLeft().startsWith('#'))
        .toList();
    final events = workflow.events;
    expect(events, contains('workflow_dispatch'));
    expect(events, isNot(contains('push')));
    expect(events, isNot(contains('schedule')));
    expect(events, contains('pull_request'));
    expect(events.difference({'workflow_dispatch', 'pull_request'}), isEmpty);
    expect(workflow.onBranches, ['branches: [master]']);

    final runsOn = workflow.runsOn;
    expect(runsOn, isNotEmpty);
    expect(
      runsOn.every((v) => v == 'windows-11-arm'),
      isTrue,
      reason: '$runsOn',
    );

    // D10, D2: без `PROCESSOR_ARCHITECTURE=ARM64` на уровне джоба `prepare`
    // поставит x64 Dart SDK, и приёмка тихо пройдёт под эмуляцией.
    final jobs = workflow.jobs;
    expect(jobs, isNotEmpty);
    for (final job in jobs) {
      expect(
        job.envValue('PROCESSOR_ARCHITECTURE'),
        'ARM64',
        reason: 'в джобе `${job.id}` нет env PROCESSOR_ARCHITECTURE: ARM64',
      );
    }

    // Критерий полной приёмки D2 и проверка архитектуры сборки (`AA64`).
    for (final needle in [
      'tool/e2e/ci_run_app_e2e.sh test:e2e:app:windows',
      'AA64',
    ]) {
      expect(
        code.any((l) => l.contains(needle)),
        isTrue,
        reason: 'в workflow нет `$needle`',
      );
    }

    // Права только на чтение, секретов джоб не получает.
    final permissionsAt = code.indexWhere((l) => l.trim() == 'permissions:');
    expect(permissionsAt, isNonNegative, reason: 'нет permissions:');
    expect(
      code
          .skip(permissionsAt + 1)
          .take(3)
          .any((l) => l.trim() == 'contents: read'),
      isTrue,
      reason: 'permissions: не содержит contents: read',
    );
    expect(
      code.where((l) => l.contains(r'${{ secrets.')),
      isEmpty,
      reason: 'секретов джоб не получает',
    );
  });
}
