// Сторож гигиены workflow CI: требование `testing-quality` «Гигиена workflow
// CI» (change `harden-ci-and-add-release-pipeline`, D2–D7;
// `docs/architecture/testing.md` §74).
//
// Почему сторож, а не ревью: закрепление action по SHA и минимальные права —
// правила цепочки поставки; одна забытая строка `@v4` возвращает риск
// подмены тега. Тест падает сообщением «файл:строка: правило».
//
// Как расширять: новое правило гигиены — функция-проверка над
// `WorkflowLines` в `support/workflow_hygiene.dart`, тест на временных файлах
// (негатив и позитив) и вызов в тесте «настоящие файлы».
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/repo_root.dart';
import 'support/workflow_hygiene.dart';

/// Корректный шаг checkout для образцов.
final _safeCheckout =
    '      - uses: actions/checkout@${'a' * 40} # v4.4.0\n'
    '        with:\n          persist-credentials: false\n';

void main() {
  group('закрепление action по SHA (на временных файлах)', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('workflow_hygiene_');
      addTearDown(() => tmp.deleteSync(recursive: true));
    });

    List<String> check(String uses) {
      final file = File(p.join(tmp.path, '.github', 'workflows', 'x.yml'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name: x\non:\n  push:\njobs:\n  a:\n    runs-on: ubuntu-latest\n'
          '    steps:\n      $uses\n',
        );
      return pinViolations([file], root: tmp.path);
    }

    // Сценарий «Action по тегу».
    test('action по тегу нарушает правило и называет файл и строку', () {
      final v = check('- uses: actions/checkout@v4');
      expect(v, hasLength(1));
      expect(v.single, contains('.github/workflows/x.yml:8'));
      expect(v.single, contains('закрепление action по SHA'));
    });

    test('короткий SHA и ветка — нарушения', () {
      expect(check('- uses: actions/checkout@abc1234 # v4.2.2'), hasLength(1));
      expect(check('- uses: actions/checkout@main'), hasLength(1));
      expect(check('- uses: actions/checkout'), hasLength(1));
    });

    // Сценарий «Action по SHA с тегом».
    test('полный SHA с комментарием версии допускается', () {
      final sha = 'a' * 40;
      expect(check('- uses: actions/checkout@$sha # v4.2.2'), isEmpty);
      expect(check('uses: actions/cache@$sha # v4.3.0'), isEmpty);
    });

    test('полный SHA без комментария версии — нарушение', () {
      final sha = 'b' * 40;
      expect(check('- uses: actions/checkout@$sha'), hasLength(1));
      expect(check('- uses: actions/checkout@$sha # v4'), hasLength(1));
      expect(check('- uses: actions/checkout@$sha # v4.2'), hasLength(1));
      expect(check('- uses: actions/checkout@$sha # pinned'), hasLength(1));
    });

    // Сценарий «Локальный action».
    test('локальный action не проверяется', () {
      expect(check('- uses: ./.github/actions/prepare'), isEmpty);
    });

    test('composite action учитывается', () {
      final file = File(
        p.join(tmp.path, '.github', 'actions', 'prepare', 'action.yml'),
      )..createSync(recursive: true);
      file.writeAsStringSync(
        'runs:\n  using: composite\n  steps:\n    - uses: dart-lang/setup-dart@v1\n',
      );
      expect(workflowFiles(tmp.path).map((f) => f.path), [file.path]);
      expect(
        pinViolations(workflowFiles(tmp.path), root: tmp.path).single,
        contains('.github/actions/prepare/action.yml:4'),
      );
    });
  });

  group('права, лимит времени и checkout (на временных файлах)', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('workflow_hygiene_');
      addTearDown(() => tmp.deleteSync(recursive: true));
    });

    File write(String name, String text) =>
        File(p.join(tmp.path, '.github', 'workflows', name))
          ..createSync(recursive: true)
          ..writeAsStringSync(text);

    /// Рабочий workflow-образец; части подменяются в тестах.
    String workflow({
      String top = 'permissions:\n  contents: read\n',
      String job = '    timeout-minutes: 5\n',
      String? step,
    }) =>
        'name: x\non:\n  push:\n$top\njobs:\n  build:\n'
        '    runs-on: ubuntu-latest\n$job    steps:\n${step ?? _safeCheckout}';

    // Сценарий «Право записи в проверке кода».
    test('contents: write на верхнем уровне — нарушение', () {
      final f = write(
        'ci.yml',
        workflow(top: 'permissions:\n  contents: write\n'),
      );
      final v = permissionsViolations([f], root: tmp.path);
      expect(v, hasLength(2));
      expect(v.join('\n'), contains('.github/workflows/ci.yml'));
      expect(v.join('\n'), contains('право записи'));
    });

    test('нет permissions верхнего уровня — нарушение', () {
      final f = write('ci.yml', workflow(top: ''));
      expect(permissionsViolations([f], root: tmp.path), hasLength(1));
    });

    test('write в джобе вне release.yml — нарушение с именем джоба', () {
      final f = write(
        'ci.yml',
        workflow(
          job:
              '    timeout-minutes: 5\n    permissions:\n'
              '      id-token: write\n',
        ),
      );
      final v = permissionsViolations([f], root: tmp.path);
      expect(v.single, contains('`build`'));
    });

    test('write в названных джобах release.yml допускается', () {
      final f = write(
        'release.yml',
        workflow().replaceFirst(
          '  build:\n',
          '  publish:\n    timeout-minutes: 5\n    permissions:\n'
              '      contents: write\n  build:\n',
        ),
      );
      expect(permissionsViolations([f], root: tmp.path), isEmpty);
    });

    test('write в другом джобе release.yml — нарушение', () {
      final f = write(
        'release.yml',
        workflow(
          job:
              '    timeout-minutes: 5\n    permissions:\n'
              '      contents: write\n',
        ),
      );
      expect(permissionsViolations([f], root: tmp.path), hasLength(1));
    });

    test('contents: read и комментарий про write — допустимо', () {
      final f = write(
        'ci.yml',
        workflow(top: 'permissions:\n  contents: read # не write\n'),
      );
      expect(permissionsViolations([f], root: tmp.path), isEmpty);
    });

    // Сценарий «Джоб без лимита времени».
    test('джоб без timeout-minutes — нарушение с файлом и джобом', () {
      final f = write('ci.yml', workflow(job: ''));
      final v = timeoutViolations([f], root: tmp.path);
      expect(v.single, contains('.github/workflows/ci.yml'));
      expect(v.single, contains('`build`'));
    });

    test('джоб с timeout-minutes допускается', () {
      final f = write('ci.yml', workflow());
      expect(timeoutViolations([f], root: tmp.path), isEmpty);
    });

    // Сценарий «Checkout с токеном в .git/config».
    test('checkout без persist-credentials — нарушение со строкой', () {
      final f = write(
        'app-e2e-macos.yml',
        workflow(step: '      - uses: actions/checkout@${'a' * 40} # v4.4.0\n'),
      );
      final v = persistCredentialsViolations([f], root: tmp.path);
      expect(v.single, contains('.github/workflows/app-e2e-macos.yml:12'));
    });

    test('persist-credentials: true — нарушение', () {
      final f = write(
        'ci.yml',
        workflow(
          step:
              '      - uses: actions/checkout@${'a' * 40} # v4.4.0\n'
              '        with:\n          persist-credentials: true\n',
        ),
      );
      expect(persistCredentialsViolations([f], root: tmp.path), hasLength(1));
    });

    test('checkout с persist-credentials: false допускается', () {
      final f = write('ci.yml', workflow());
      expect(persistCredentialsViolations([f], root: tmp.path), isEmpty);
    });

    test('не checkout-шаги не проверяются', () {
      final f = write(
        'ci.yml',
        workflow(step: '      - uses: actions/cache@${'a' * 40} # v4.3.0\n'),
      );
      expect(persistCredentialsViolations([f], root: tmp.path), isEmpty);
    });
  });

  group('версия FVM и кэш prepare (на временных файлах)', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('workflow_hygiene_');
      addTearDown(() => tmp.deleteSync(recursive: true));
    });

    File action(String text) =>
        File(p.join(tmp.path, '.github', 'actions', 'prepare', 'action.yml'))
          ..createSync(recursive: true)
          ..writeAsStringSync('runs:\n  using: composite\n  steps:\n$text');

    String activate(
      String run, {
      String env = '          FVM_VERSION: 3.1.0\n',
    }) =>
        '    - name: Activate FVM\n      shell: bash\n'
        '${env.isEmpty ? '' : '      env:\n$env'}'
        '      run: |\n        $run\n';

    // Сценарий «FVM без версии».
    test('активация без версии — нарушение со строкой', () {
      final f = action(activate('dart pub global activate fvm', env: ''));
      final v = fvmVersionViolations([f], root: tmp.path);
      expect(v.single, contains('.github/actions/prepare/action.yml:'));
      expect(v.single, contains('версия FVM'));
    });

    test('литерал версии в команде — нарушение', () {
      final f = action(activate('dart pub global activate fvm 3.1.0'));
      expect(fvmVersionViolations([f], root: tmp.path), hasLength(1));
    });

    test('FVM_VERSION читается, но не задана в env — нарушение', () {
      final f = action(
        activate('dart pub global activate fvm "\$FVM_VERSION"', env: ''),
      );
      expect(fvmVersionViolations([f], root: tmp.path), hasLength(1));
    });

    test('пустая FVM_VERSION — нарушение', () {
      final f = action(
        activate(
          'dart pub global activate fvm "\$FVM_VERSION"',
          env: '          FVM_VERSION:\n',
        ),
      );
      expect(fvmVersionViolations([f], root: tmp.path), hasLength(1));
    });

    test('версия из FVM_VERSION допускается во всех написаниях', () {
      for (final arg in [
        '"\$FVM_VERSION"',
        '\$FVM_VERSION',
        '"\${FVM_VERSION}"',
      ]) {
        final f = action(activate('dart pub global activate fvm $arg'));
        expect(fvmVersionViolations([f], root: tmp.path), isEmpty, reason: arg);
      }
    });

    test('комментарий с командой не считается', () {
      final f = action(
        activate('# dart pub global activate fvm\n        true'),
      );
      expect(fvmVersionViolations([f], root: tmp.path), isEmpty);
    });

    String cache(String keys) =>
        '    - uses: actions/cache@${'a' * 40} # v4.3.0\n      with:\n$keys';

    test('ключ кэша без runner.arch — нарушение', () {
      final f = action(
        cache(
          '        key: fvm-\${{ runner.os }}-x\n'
          '        restore-keys: fvm-\${{ runner.os }}-\n',
        ),
      );
      expect(cacheArchViolations([f], root: tmp.path), hasLength(2));
    });

    test('runner.arch только в key, не в restore-keys — нарушение', () {
      final f = action(
        cache(
          '        key: fvm-\${{ runner.os }}-\${{ runner.arch }}-x\n'
          '        restore-keys: fvm-\${{ runner.os }}-\n',
        ),
      );
      final v = cacheArchViolations([f], root: tmp.path);
      expect(v.single, contains('restore-keys'));
    });

    test('runner.arch в key и блочных restore-keys допускается', () {
      final f = action(
        cache(
          '        key: fvm-\${{ runner.os }}-\${{ runner.arch }}-x\n'
          '        restore-keys: |\n'
          '          fvm-\${{ runner.os }}-\${{ runner.arch }}-\n',
        ),
      );
      expect(cacheArchViolations([f], root: tmp.path), isEmpty);
    });
  });

  group('concurrency приёмки (на временных файлах)', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('workflow_hygiene_');
      addTearDown(() => tmp.deleteSync(recursive: true));
    });

    File write(String name, String concurrency) =>
        File(p.join(tmp.path, '.github', 'workflows', name))
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'name: x\non:\n  push:\n$concurrency\njobs:\n  a:\n'
            '    runs-on: ubuntu-latest\n',
          );

    const good =
        'concurrency:\n'
        '  group: app-e2e-x-\${{ github.ref }}-\${{ github.event_name == '
        "'workflow_dispatch' && github.run_id || 'pr' }}\n"
        "  cancel-in-progress: \${{ github.event_name == 'pull_request' }}\n";

    // Сценарий «Ручные запуски приёмки не вытесняют друг друга».
    test('группа без run_id для workflow_dispatch — нарушение', () {
      final f = write(
        'app-e2e-linux.yml',
        'concurrency:\n  group: app-e2e-linux-\${{ github.ref }}\n'
            "  cancel-in-progress: \${{ github.event_name == 'pull_request' }}\n",
      );
      final v = concurrencyViolations([f], root: tmp.path);
      expect(v.single, contains('.github/workflows/app-e2e-linux.yml'));
      expect(v.single, contains('github.run_id'));
    });

    test('cancel-in-progress: true — нарушение', () {
      final f = write(
        'app-e2e-linux.yml',
        good.replaceFirst(
          RegExp(r'cancel-in-progress:.*'),
          'cancel-in-progress: true',
        ),
      );
      expect(concurrencyViolations([f], root: tmp.path), hasLength(1));
    });

    test('cancel-in-progress без pull_request или без ключа — нарушение', () {
      final f = write(
        'app-e2e-linux.yml',
        good.replaceFirst(
          RegExp(r'cancel-in-progress:.*'),
          "cancel-in-progress: \${{ github.event_name == 'push' }}",
        ),
      );
      expect(concurrencyViolations([f], root: tmp.path), hasLength(1));
      final g = write('app-e2e-macos.yml', 'concurrency:\n  group: x\n');
      expect(concurrencyViolations([g], root: tmp.path), hasLength(2));
    });

    test('нет блока concurrency — нарушение', () {
      final f = write('app-e2e-windows.yml', '');
      expect(concurrencyViolations([f], root: tmp.path), hasLength(2));
    });

    test('группа с run_id и cancel только для pull_request допускается', () {
      final f = write('app-e2e-linux.yml', good);
      expect(concurrencyViolations([f], root: tmp.path), isEmpty);
    });

    test('блочная форма group допускается', () {
      final f = write(
        'app-e2e-linux.yml',
        'concurrency:\n  group: >-\n    app-e2e-linux-\${{ github.ref }}-'
            "\${{ github.event_name == 'workflow_dispatch' && github.run_id }}\n"
            "  cancel-in-progress: \${{ github.event_name == 'pull_request' }}\n",
      );
      expect(concurrencyViolations([f], root: tmp.path), isEmpty);
    });

    test('остальные workflow не проверяются', () {
      final f = write('ci.yml', '');
      expect(concurrencyViolations([f], root: tmp.path), isEmpty);
    });
  });

  group('общие шаги приёмки в prepare (на временных файлах)', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('workflow_hygiene_');
      addTearDown(() => tmp.deleteSync(recursive: true));
    });

    List<String> check(String steps, {String name = 'app-e2e-linux.yml'}) {
      final f = File(p.join(tmp.path, '.github', 'workflows', name))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name: x\non:\n  push:\njobs:\n  a:\n    runs-on: ubuntu-latest\n'
          '    steps:\n$steps',
        );
      return e2ePrepareViolations([f], root: tmp.path);
    }

    const good =
        '      - uses: ./.github/actions/prepare\n'
        '        with:\n          link-sdk: \'true\'\n'
        '      - run: bash tool/e2e/ci_run_app_e2e.sh\n';

    // Сценарий D7: общие шаги приёмки живут в prepare.
    test('prepare с link-sdk и без своих шагов допускается', () {
      expect(check(good), isEmpty);
    });

    test('prepare без link-sdk — нарушение', () {
      final v = check('      - uses: ./.github/actions/prepare\n');
      expect(v.single, contains('link-sdk'));
    });

    test('link-sdk: false — нарушение', () {
      final v = check(good.replaceFirst("'true'", "'false'"));
      expect(v.single, contains('link-sdk'));
    });

    test('нет шага prepare — нарушение', () {
      final v = check('      - run: echo\n');
      expect(v.single, contains('prepare'));
    });

    test('свой fvm use — нарушение', () {
      final v = check('$good      - run: fvm use --force\n');
      expect(v.single, contains('fvm use'));
    });

    test('свой flutter doctor — нарушение', () {
      final v = check('$good      - run: fvm flutter doctor -v\n');
      expect(v.single, contains('flutter doctor'));
    });

    test('упоминание в комментарии не считается', () {
      expect(
        check('$good      # fvm use и flutter doctor — в prepare (D7)\n'),
        isEmpty,
      );
    });

    test('остальные workflow не проверяются', () {
      expect(check('      - run: fvm use\n', name: 'ci.yml'), isEmpty);
    });
  });

  group('настоящие workflow и actions', () {
    final root = repoRoot();
    final files = workflowFiles(root);

    test('есть файлы для проверки', () {
      expect(files, isNotEmpty, reason: 'нет файлов в $root/.github');
    });

    void expectClean(List<String> violations) =>
        expect(violations, isEmpty, reason: '\n${violations.join('\n')}');

    test('закреплены по SHA', () {
      expectClean(pinViolations(files, root: root));
    });

    test('права токена минимальны', () {
      expectClean(permissionsViolations(files, root: root));
    });

    test('у каждого джоба есть timeout-minutes', () {
      expectClean(timeoutViolations(files, root: root));
    });

    // Красный до задачи 1.5: ci.yml, app-e2e-macos.yml и
    // app-e2e-windows.yml не задают persist-credentials: false.
    test('checkout не сохраняет токен', () {
      expectClean(persistCredentialsViolations(files, root: root));
    });

    // Красный до задачи 1.7: `prepare` активирует FVM без версии.
    test('версия FVM задана одной переменной', () {
      expectClean(fvmVersionViolations(files, root: root));
    });

    // Красный до задачи 1.7: в ключе кэша `prepare` нет runner.arch.
    test('ключ кэша содержит runner.arch', () {
      expectClean(cacheArchViolations(files, root: root));
    });

    // Красный до задачи 1.9: группы `app-e2e-*.yml` без `github.run_id`.
    test('ручные запуски приёмки не вытесняют друг друга', () {
      expectClean(concurrencyViolations(files, root: root));
    });

    // Красный до задачи 1.13: у `prepare` нет входа `link-sdk`, а в трёх
    // `app-e2e-*.yml` свои шаги `fvm use` и `flutter doctor`.
    test('приёмка берёт общие шаги из prepare', () {
      expectClean(e2ePrepareViolations(files, root: root));
    });
  });
}
