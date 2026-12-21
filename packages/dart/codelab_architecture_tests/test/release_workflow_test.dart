// Сторож workflow выпуска: требования `release-pipeline` «Workflow выпуска»,
// «Артефакты выпуска» (параметры `msix:create`), «Подпись и нотаризация
// артефактов» (секреты через `env:`, очистка), «Аттестации происхождения»
// — change `harden-ci-and-add-release-pipeline`, D4, D8, D9, D15, D21, D26.
//
// Почему сторож: выпуск подписывает и публикует артефакты, а секрет не в
// том джобе или событие `pull_request` ломают цепочку поставки молча.
//
// Негативные пути идут на временных файлах, а не на настоящем workflow.
// Общие правила секретов и MSIX проверяют существующие шаги, а отдельные
// тесты D19–D22 требуют их наличия. Свойства безопасности (ревью 2б):
// `prepare` без кэша, артефакты по явным именам, проверка тега и сумм.
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/release_workflow.dart';
import 'support/repo_root.dart';
import 'support/workflow_hygiene.dart';

const _sha = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

/// Образец `publish` (фаза 2б): окружение release, запись `contents`, сверка
/// тега и сумм.
const _publish =
    '  publish:\n'
    '    needs: [checksums]\n'
    "    if: github.event_name == 'push'\n"
    '    runs-on: ubuntu-24.04\n'
    '    environment: release\n'
    '    permissions:\n      contents: write\n'
    '    steps:\n'
    '      - name: Тег\n'
    '        env:\n          SHA: \${{ github.sha }}\n'
    '        run: gh api "repos/\$REPO/git/ref/tags/\$TAG"\n'
    '      - name: Суммы\n'
    '        run: sha256sum -c SHA256SUMS\n';

/// D26. Изменяем по одному свойству в заведомо допустимом образце.
/// Единственный источник субъектов — проверенный список файлов D13.
const _attest =
    '''
  attest:
    needs: [checksums]
    if: >-
      !cancelled() && github.event_name == 'push' && needs.checksums.result == 'success'
    runs-on: ubuntu-24.04
    permissions:
      contents: read
      id-token: write
      attestations: write
    steps:
      - uses: actions/download-artifact@$_sha # v4.3.0
        with:
          name: release-files
          path: release
      - run: cd release && sha256sum -c SHA256SUMS
      - uses: actions/attest-build-provenance@$_sha # v4.2.2
        with:
          subject-checksums: release/SHA256SUMS
          create-storage-record: false
''';

/// Образец `checksums`: явные имена артефактов и перечень полноты D12.
const _checksums =
    '  checksums:\n'
    '    needs: [build-cli, build-desktop]\n'
    '    runs-on: ubuntu-24.04\n'
    '    steps:\n'
    '      - uses: actions/download-artifact@$_sha # v4.3.0\n'
    '        with:\n          name: build-cli-linux-x64\n          path: artifacts/x\n'
    '      - run: |\n'
    '          for n in \\\n'
    '            CodeLab-\$VERSION-macos-universal.dmg codelab-app-\$VERSION-windows-x64.zip \\\n'
    '            codelab-cli-\$VERSION-windows-x64.zip codelab-app_\${VERSION}_amd64.deb \\\n'
    '            codelab-app-\$VERSION-windows-arm64.zip \\\n'
    '            codelab-cli-\$VERSION-windows-arm64.zip \\\n'
    '            codelab-app-\$VERSION-linux-x64.tar.gz; do echo \$n; done\n';

const _buildCli =
    '  build-cli:\n'
    '    needs: verify\n'
    '    runs-on: ubuntu-22.04\n'
    '    steps:\n'
    '      - uses: ./.github/actions/prepare\n        with:\n          cache: \'false\'\n'
    '      - run: echo build\n';

const _buildDesktop =
    '  build-desktop:\n'
    '    needs: verify\n'
    '    runs-on: macos-15\n'
    '    steps:\n      - run: echo desktop\n';

/// Шаг проверки `Machine` (D4): тело содержит оба ожидаемых значения.
const _machineRun =
    "          if (\$m -ne 'AA64' -and \$m -ne '8664') { exit 1 }\n";

/// Шаг проверки пакета MSIX (D4): `ProcessorArchitecture` против `$env:ARCH`.
const _msixRun =
    "          if (\$Matches[1] -ne \$env:ARCH) { Write-Host 'ProcessorArchitecture'; exit 1 }\n";

/// Условие шага по умолчанию (допустимое по D11.3).
const _msixIf =
    "if: runner.os == 'Windows' && github.event_name == 'workflow_dispatch' && needs.verify.outputs.windows_signing_mode == 'dry-run'";
const _winIf = "if: runner.os == 'Windows'";

/// Образец `build-cli` с матрицей Windows (D3, D8). Параметры — места, где
/// негативные тесты ломают по одному свойству правила D11.3.
String _armCli({
  bool arm = true,
  String armOs = 'windows-11-arm',
  String armPa = 'ARM64',
  String x64Pa = 'AMD64',
  String envPa = '\${{ matrix.processor-architecture }}',
  String check = _machineRun,
  String checkIf = _winIf,
  String checkExtra = '',
}) =>
    '  build-cli:\n'
    '    needs: verify\n'
    '    runs-on: \${{ matrix.os }}\n'
    '    env:\n      PROCESSOR_ARCHITECTURE: $envPa\n'
    '    strategy:\n      matrix:\n        include:\n'
    '          - target: linux-x64\n            os: ubuntu-22.04\n'
    '          - target: windows-x64\n            os: windows-2022\n'
    '            processor-architecture: $x64Pa\n'
    '${arm ? '          - target: windows-arm64\n            os: $armOs\n            processor-architecture: $armPa\n' : ''}'
    '    steps:\n'
    '      - uses: ./.github/actions/prepare\n        with:\n          cache: \'false\'\n'
    '      - name: Архитектура\n        $checkIf\n$checkExtra        shell: pwsh\n'
    '        run: |\n$check';

/// Образец `build-desktop` с матрицей Windows (D2–D4): дополнительно `arch` и
/// каталог `Release` по `ARCH`.
String _armDesktop({
  bool arm = true,
  String armOs = 'windows-11-arm',
  String armPa = 'ARM64',
  String armArch = 'arm64',
  String x64Pa = 'AMD64',
  String envPa = '\${{ matrix.processor-architecture }}',
  String check = _machineRun,
  String checkIf = _winIf,
  String checkExtra = '',
  bool msixStep = true,
  String msix = _msixRun,
  String msixIf = _msixIf,
  String msixExtra = '',
  String path = 'apps/codelab_desktop/build/windows/\$ARCH/runner/Release',
}) =>
    '  build-desktop:\n'
    '    needs: verify\n'
    '    runs-on: \${{ matrix.os }}\n'
    '    env:\n      PROCESSOR_ARCHITECTURE: $envPa\n'
    '    strategy:\n      matrix:\n        include:\n'
    '          - target: macos-universal\n            os: macos-15\n'
    '          - target: windows-x64\n            os: windows-2022\n'
    '            arch: x64\n            processor-architecture: $x64Pa\n'
    '${arm ? '          - target: windows-arm64\n            os: $armOs\n            arch: $armArch\n            processor-architecture: $armPa\n' : ''}'
    '    steps:\n'
    '      - uses: ./.github/actions/prepare\n        with:\n          cache: \'false\'\n'
    '      - name: Каталог Release\n        if: runner.os == \'Windows\'\n        shell: bash\n'
    '        env:\n          ARCH: \${{ matrix.arch }}\n'
    '        run: ls $path\n'
    '      - name: Архитектура\n        $checkIf\n$checkExtra        shell: pwsh\n'
    '        run: |\n$check'
    '${msixStep ? '      - name: Архитектура пакета MSIX\n        $msixIf\n$msixExtra        shell: pwsh\n        run: |\n$msix' : ''}';

/// Основа временных файлов. Для полного графа D26 передайте `_attest`
/// в `extraJobs` и соответствующий ему `publish`.
String _release({
  String on = "  push:\n    tags: ['v*']\n  workflow_dispatch:\n",
  String extraJobs = '',
  String publish = _publish,
  String checksums = _checksums,
  String buildCli = _buildCli,
  String buildDesktop = _buildDesktop,
}) =>
    'name: release\n'
    'on:\n$on'
    'permissions:\n  contents: read\n'
    'concurrency:\n'
    "  group: release-\${{ github.ref }}-\${{ github.event_name == 'workflow_dispatch' && github.run_id || '' }}\n"
    '  cancel-in-progress: false\n'
    'jobs:\n'
    '  verify:\n'
    '    runs-on: ubuntu-24.04\n'
    '    permissions:\n      contents: read\n      actions: read\n'
    '    steps:\n      - run: echo verify\n'
    '$buildCli'
    '$buildDesktop'
    '$checksums'
    '$publish'
    '$extraJobs';

/// Образец подписывающего джоба с очисткой.
const _signMac =
    '  sign-macos:\n'
    '    needs: [build-cli, build-desktop]\n'
    '    runs-on: macos-15\n'
    "    environment: \${{ github.event_name == 'push' && 'release' || '' }}\n"
    '    steps:\n'
    '      - name: Импорт сертификата\n'
    '        env:\n'
    '          CERT: \${{ secrets.MACOS_CERTIFICATE_P12_BASE64 }}\n'
    '        run: echo "\$CERT" | base64 -d > "\$RUNNER_TEMP/c.p12"\n'
    '      - name: Очистка\n'
    '        if: always()\n'
    '        run: rm -f "\$RUNNER_TEMP/c.p12"\n';

void main() {
  late Directory tmp;
  late String root;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('release_workflow_');
    root = tmp.path;
    addTearDown(() => tmp.deleteSync(recursive: true));
  });

  File write(String text) =>
      File(p.join(root, '.github', 'workflows', 'release.yml'))
        ..createSync(recursive: true)
        ..writeAsStringSync(text);

  final publishGate = _publish
      .replaceFirst('[checksums]', '[checksums, attest]')
      .replaceFirst(
        "== 'push'",
        "== 'push' && needs.attest.result == 'success'",
      );
  const verifyCommand =
      r'gh attestation verify <файл> --repo $GITHUB_REPOSITORY';
  final publishWithAttest =
      '$publishGate      - run: |\n'
      '          cat >> "\$RUNNER_TEMP/notes.md" <<NOTE\n'
      '          - Проверка происхождения: $verifyCommand\n'
      '          NOTE\n';

  group('образец (временные файлы)', () {
    test('образец до D20 проходит базовые проверки', () {
      final f = write(
        _release(
          extraJobs: _signMac + _attest,
          publish: publishWithAttest,
          checksums: _checksums.replaceFirst(
            '[build-cli, build-desktop]',
            '[build-cli, build-desktop, sign-macos]',
          ),
        ),
      );
      expect(releaseEventsViolations(f, root: root), isEmpty);
      expect(releaseJobsViolations(f, root: root), isEmpty);
      expect(releasePermissionsViolations(f, root: root), isEmpty);
      expect(releaseSecretScopeViolations(f, root: root), isEmpty);
      expect(releaseMsixViolations(f, root: root), isEmpty);
      expect(releaseSecretHandlingViolations(f, root: root), isEmpty);
      expect(releaseSafetyViolations(f, root: root), isEmpty);
    });
  });

  group('события и pull request (временные файлы)', () {
    // Сценарий «Выпуск не идёт на pull request».
    test('pull_request в on: нарушение называет событие', () {
      final f = write(
        _release(
          on: "  push:\n    tags: ['v*']\n  workflow_dispatch:\n  pull_request:\n",
        ),
      );
      final v = releaseEventsViolations(f, root: root);
      expect(v, hasLength(1));
      expect(v.single, contains('pull_request'));
    });

    test('schedule и push веток — нарушения', () {
      expect(
        releaseEventsViolations(
          write(
            _release(
              on: "  push:\n    tags: ['v*']\n  workflow_dispatch:\n  schedule:\n    - cron: '0 3 * * *'\n",
            ),
          ),
          root: root,
        ),
        contains(contains('schedule')),
      );
      expect(
        releaseEventsViolations(
          write(
            _release(
              on: "  push:\n    branches: [master]\n    tags: ['v*']\n  workflow_dispatch:\n",
            ),
          ),
          root: root,
        ),
        contains(contains('branches')),
      );
    });

    test('push без тегов v* и без workflow_dispatch — нарушения', () {
      expect(
        releaseEventsViolations(
          write(_release(on: '  push:\n  workflow_dispatch:\n')),
          root: root,
        ),
        contains(contains('tags')),
      );
      expect(
        releaseEventsViolations(
          write(_release(on: "  push:\n    tags: ['v*']\n")),
          root: root,
        ),
        contains(contains('workflow_dispatch')),
      );
    });
  });

  group('Аттестации происхождения (D26)', () {
    String sample(String job) =>
        _release(extraJobs: job, publish: publishWithAttest);

    List<String> violations(String text) {
      final file = write(text);
      return [
        ...pinViolations([file], root: root),
        ...releaseJobsViolations(file, root: root),
        ...releasePermissionsViolations(file, root: root),
        ...releaseSafetyViolations(file, root: root),
      ];
    }

    test('допустим комплект из манифеста без дополнительных прав', () {
      expect(violations(sample(_attest)), isEmpty);
    });

    test('отсутствие attest недопустимо даже без упоминания в publish', () {
      expect(
        releaseJobsViolations(write(_release()), root: root),
        contains(contains('`attest`')),
      );
    });

    for (final (before, after) in [
      ('needs: [checksums]', 'needs: [verify]'),
      ('!cancelled() && ', ''),
      ('path: release', 'path: release\n          run-id: 123'),
      ('path: release', 'path: elsewhere'),
      ("== 'push'", "== 'workflow_dispatch'"),
      ("== 'push'", "== 'push' || true"),
      ("== 'success'", "== 'failure'"),
      ('    steps:', '    continue-on-error: true\n    steps:'),
      ('id-token: write', 'id-token: read'),
      ('attestations: write', 'attestations: read'),
      ('contents: read', 'contents: write'),
      ('name: release-files', 'name: sign-macos'),
      ('sha256sum -c SHA256SUMS', 'echo ok'),
      ('attest-build-provenance@$_sha', 'attest-build-provenance@v4'),
      ('attest-build-provenance', 'attest-sbom'),
      ('subject-checksums: release/SHA256SUMS', 'subject-path: release/*'),
      ('subject-checksums: release/SHA256SUMS', 'subject-checksums: other'),
      ('create-storage-record: false', 'create-storage-record: true'),
      (
        '        with:\n          subject-checksums:',
        '        if: false\n        with:\n          subject-checksums:',
      ),
      (
        '        with:\n          subject-checksums:',
        '        continue-on-error: true\n        with:\n          subject-checksums:',
      ),
    ]) {
      final mutation = '$before → $after'.replaceAll(RegExp(r'\s+'), ' ');
      test('attest отклоняет замену $mutation', () {
        final changed = _attest.replaceFirst(before, after);
        expect(changed, isNot(_attest));
        expect(violations(sample(changed)), isNotEmpty);
      });
    }

    test('примечание выпуска объясняет проверку происхождения', () {
      final changed = sample(
        _attest,
      ).replaceFirst('gh attestation verify', 'gh version');
      expect(violations(changed), isNotEmpty);
    });

    test('команда в журнале после NOTE не попадает в примечание выпуска', () {
      final changed = sample(_attest)
          .replaceFirst(verifyCommand, 'gh version')
          .replaceFirst(
            '          NOTE\n',
            '          NOTE\n          echo "$verifyCommand"\n',
          );
      expect(violations(changed), contains(contains('gh attestation verify')));
    });

    test(
      'настоящий release.yml требует успешный attest и снимает временную блокировку',
      () {
        final workflow = File(
          p.join(repoRoot(), '.github', 'workflows', 'release.yml'),
        ).readAsStringSync();
        expect(workflow, contains('\n  attest:\n'));
        expect(workflow, isNot(contains('Выпуск без аттестаций запрещён')));
        const passed = "needs.attest.result == 'success'";
        for (final bypass in [
          "needs.attest.result == 'skipped'",
          "needs.attest.result == 'failure'",
          "($passed || true)",
        ]) {
          final changed = workflow.replaceFirst(passed, bypass);
          expect(changed, isNot(workflow));
          expect(
            releaseWindowsModeViolations(write(changed), root: root),
            contains(contains('`publish`')),
          );
        }
      },
    );
  });

  group('форма джобов (временные файлы)', () {
    test('нет обязательных джобов', () {
      final f = write(
        'name: r\non:\n  push:\n    tags: [v*]\n  workflow_dispatch:\npermissions:\n  contents: read\njobs:\n  other:\n    runs-on: ubuntu-24.04\n    steps:\n      - run: x\n',
      );
      final v = releaseJobsViolations(f, root: root);
      expect(v, contains(contains('`verify`')));
      expect(v, contains(contains('`build-cli`')));
      expect(v, contains(contains('`build-desktop`')));
      expect(v, contains(contains('`checksums`')));
      expect(v, contains(contains('`publish`')));
    });

    test('runs-on с -latest и тест app на устройстве', () {
      final f = write(
        _release()
            .replaceFirst('ubuntu-22.04', 'ubuntu-latest')
            .replaceFirst('echo build', 'melos run test:e2e:app:linux'),
      );
      final v = releaseJobsViolations(f, root: root);
      expect(v, contains(contains('-latest')));
      expect(v, contains(contains('на устройстве')));
    });

    test('concurrency: cancel-in-progress и группа без run_id', () {
      final f = write(
        _release().replaceFirst(
          'cancel-in-progress: false',
          'cancel-in-progress: true',
        ),
      );
      expect(
        releaseJobsViolations(f, root: root),
        contains(contains('cancel-in-progress')),
      );
      final g = write(
        _release().replaceFirst(
          RegExp(r'  group: .*\n'),
          '  group: release-\${{ github.ref }}\n',
        ),
      );
      expect(
        releaseJobsViolations(g, root: root),
        contains(contains('github.run_id')),
      );
    });

    test('сборка не зависит от verify; publish без условия push', () {
      final f = write(
        _release(
          publish: _publish.replaceFirst(
            "    if: github.event_name == 'push'\n",
            '',
          ),
        ).replaceFirst('    needs: verify\n', ''),
      );
      final v = releaseJobsViolations(f, root: root);
      expect(v, contains(contains('`build-cli` не зависит от `verify`')));
      expect(v, contains(contains("github.event_name == 'push'")));
      expect(v, contains(contains('от `attest`')));
    });

    test('publish без needs: attest, когда attest есть, — нарушение', () {
      final f = write(
        _release(
          extraJobs:
              '  attest:\n    needs: [checksums]\n    if: github.event_name == \'push\'\n    runs-on: ubuntu-24.04\n    permissions:\n      id-token: write\n      attestations: write\n    steps:\n      - run: x\n',
        ),
      );
      expect(
        releaseJobsViolations(f, root: root),
        contains(contains('`publish` не зависит от `attest`')),
      );
    });

    test('у verify нет actions: read', () {
      final f = write(_release().replaceFirst('      actions: read\n', ''));
      expect(
        releaseJobsViolations(f, root: root),
        contains(contains('actions: read')),
      );
    });
  });

  group('права (временные файлы)', () {
    test('write у build-cli и attestations у publish — нарушения', () {
      final f = write(
        _release(
          publish: _publish.replaceFirst(
            '      contents: write\n',
            '      contents: write\n      attestations: write\n',
          ),
        ).replaceFirst(
          '    runs-on: ubuntu-22.04\n',
          '    runs-on: ubuntu-22.04\n    permissions:\n      contents: write\n',
        ),
      );
      final v = releasePermissionsViolations(f, root: root);
      expect(v, contains(contains('`contents: write` в `build-cli`')));
      expect(v, contains(contains('`attestations: write` в `publish`')));
    });

    test('верхний уровень не contents: read', () {
      final f = write(
        _release().replaceFirst(
          'permissions:\n  contents: read\nconcurrency',
          'permissions:\n  contents: write\nconcurrency',
        ),
      );
      expect(
        releasePermissionsViolations(f, root: root),
        contains(contains('верхний уровень')),
      );
    });

    test('id-token у sign-windows допустим, contents: write — нет', () {
      String sw(String perms) =>
          '  sign-windows:\n    needs: [build-cli]\n    runs-on: windows-2022\n    environment: release\n    permissions:\n$perms    steps:\n      - run: x\n';
      expect(
        releasePermissionsViolations(
          write(_release(extraJobs: sw('      id-token: write\n'))),
          root: root,
        ),
        isEmpty,
      );
      expect(
        releasePermissionsViolations(
          write(_release(extraJobs: sw('      contents: write\n'))),
          root: root,
        ),
        contains(contains('sign-windows')),
      );
    });
  });

  group('секреты вне подписывающего джоба (временные файлы)', () {
    // Сценарий «Секрет вне подписывающего джоба».
    test('secrets.* в build-desktop называет джоб и секрет', () {
      final f = write(
        _release().replaceFirst(
          '      - run: echo desktop\n',
          '      - run: x\n        env:\n          K: \${{ secrets.MACOS_CERTIFICATE_P12_BASE64 }}\n',
        ),
      );
      final v = releaseSecretScopeViolations(f, root: root);
      expect(v, hasLength(1));
      expect(v.single, contains('build-desktop'));
      expect(v.single, contains('MACOS_CERTIFICATE_P12_BASE64'));
    });

    test('GITHUB_TOKEN допустим везде, окружение у чужого джоба — нет', () {
      final ok = write(
        _release()
            .replaceFirst('echo build', 'gh x')
            .replaceFirst(
              '      - run: gh x\n',
              "      - run: gh x\n        env:\n          T: \${{ secrets.GITHUB_TOKEN }}\n",
            ),
      );
      expect(releaseSecretScopeViolations(ok, root: root), isEmpty);
      final bad = write(
        _release().replaceFirst(
          '    runs-on: ubuntu-22.04\n',
          '    runs-on: ubuntu-22.04\n    environment: release\n',
        ),
      );
      expect(
        releaseSecretScopeViolations(bad, root: root),
        contains(contains('`build-cli`')),
      );
    });

    test('publish без окружения release — нарушение', () {
      final f = write(
        _release(
          publish: _publish.replaceFirst('    environment: release\n', ''),
        ),
      );
      expect(
        releaseSecretScopeViolations(f, root: root),
        contains(contains('`publish`')),
      );
    });
  });

  group('MSIX без тестового сертификата (временные файлы)', () {
    String sign(String run, {String env = ''}) =>
        '  sign-windows:\n    needs: [build-cli]\n    runs-on: windows-2022\n'
        '    steps:\n      - name: msix\n$env        run: $run\n';

    test('без шага msix:create правило не срабатывает (до фазы 2б)', () {
      expect(releaseMsixViolations(write(_release()), root: root), isEmpty);
    });

    test('упаковка в sign-windows на тегах запрещена', () {
      final f = write(
        _release(
          extraJobs: sign(
            r'fvm dart run msix:create --build-windows false --sign-msix false --publisher "$MSIX_PUBLISHER" --architecture "$ARCH"',
            env:
                '        env:\n          MSIX_PUBLISHER: \${{ vars.MSIX_PUBLISHER }}\n'
                '          ARCH: \${{ matrix.arch }}\n',
          ),
        ),
      );
      expect(
        releaseMsixViolations(f, root: root),
        contains(contains('`sign-windows`')),
      );
    });

    // add-windows-arm64-release, D6, D11.2; сценарий «msix:create без явной
    // архитектуры».
    test('msix:create без --architecture — нарушение', () {
      final f = write(
        _release(
          extraJobs: sign(
            'fvm dart run msix:create --build-windows false --sign-msix false --publisher \${{ vars.MSIX_PUBLISHER }}',
          ),
        ),
      );
      expect(
        releaseMsixViolations(f, root: root),
        contains(contains('нет `--architecture`')),
      );
    });

    test('--architecture с литералом или не из matrix.arch — нарушение', () {
      const base =
          'fvm dart run msix:create --build-windows false --sign-msix false --publisher \${{ vars.MSIX_PUBLISHER }}';
      for (final literal in ['arm64', 'x64', '"arm64"']) {
        final f = write(
          _release(extraJobs: sign('$base --architecture $literal')),
        );
        expect(
          releaseMsixViolations(f, root: root),
          contains(contains('литералом')),
          reason: literal,
        );
      }
      // Переменная шага есть, но её значение не из матрицы.
      final fixed = write(
        _release(
          extraJobs: sign(
            '$base --architecture "\$ARCH"',
            env: '        env:\n          ARCH: arm64\n',
          ),
        ),
      );
      expect(
        releaseMsixViolations(fixed, root: root),
        contains(contains('не из `matrix.arch`')),
      );
    });

    // Сценарий «MSIX без тестового сертификата».
    test('нет --sign-msix false, --build-windows false, чужой publisher', () {
      final f = write(
        _release(
          extraJobs: sign('fvm dart run msix:create --publisher "CN=Test"'),
        ),
      );
      final v = releaseMsixViolations(f, root: root);
      expect(v, contains(contains('--sign-msix false')));
      expect(v, contains(contains('--build-windows false')));
      expect(v, contains(contains('vars.MSIX_PUBLISHER')));
    });

    test('msix:create вне build-desktop — нарушение', () {
      final f = write(
        _release().replaceFirst(
          'echo build',
          'fvm dart run msix:create --build-windows false --sign-msix false --publisher \${{ vars.MSIX_PUBLISHER }}',
        ),
      );
      expect(
        releaseMsixViolations(f, root: root),
        contains(contains('`build-cli`')),
      );
    });
  });

  // Задача 2.9: временная упаковка MSIX в build-desktop без подписи.
  group('MSIX в build-desktop (временные файлы)', () {
    const goodRun =
        '          if [ -z "\$MSIX_PUBLISHER" ]; then\n'
        '            MSIX_PUBLISHER="CN=CodeLab Dry Run"\n'
        '          fi\n'
        '          fvm dart run msix:create '
        '--build-windows false --sign-msix false --publisher "\$MSIX_PUBLISHER" '
        '--architecture "\$ARCH" '
        '--output-name "codelab-app-\$VERSION-\$TARGET" --output-path "\$GITHUB_WORKSPACE/dist"\n';

    String release({
      String run = goodRun,
      String cond =
          "        $_msixIf\n"
          '        working-directory: apps/codelab_desktop\n',
      String env =
          '        env:\n          MSIX_PUBLISHER: \${{ vars.MSIX_PUBLISHER }}\n'
          '          ARCH: \${{ matrix.arch }}\n'
          '          TARGET: \${{ matrix.target }}\n',
    }) => _release().replaceFirst(
      '    steps:\n      - run: echo desktop\n',
      '    steps:\n      - name: MSIX\n$cond$env        run: |\n$run',
    );

    test('верный шаг проходит, build-desktop допустим старому правилу', () {
      final f = write(release());
      expect(releaseMsixDryRunViolations(f, root: root), isEmpty);
      expect(releaseMsixViolations(f, root: root), isEmpty);
    });

    test('нет шага msix:create — нарушение называет build-desktop', () {
      expect(
        releaseMsixDryRunViolations(write(_release()), root: root),
        contains(contains('нет шага `msix:create`')),
      );
    });

    test('нет флагов, имени, вывода и условия Windows', () {
      final f = write(
        release(
          cond: '',
          run: '          fvm dart run msix:create --publisher "CN=X"\n',
        ),
      );
      final v = releaseMsixDryRunViolations(f, root: root).join('\n');
      for (final part in [
        'условия Windows',
        'не из `apps/codelab_desktop`',
        '--build-windows false',
        '--sign-msix false',
        '--output-name',
        '--output-path',
        '`--publisher` не из переменной',
        'заглушки',
      ]) {
        expect(v, contains(part));
      }
    });

    // Прогон 47836322530: melos exec режет «CN=CodeLab Dry Run» по пробелам.
    test('melos exec с --publisher запрещён, публикатор без кавычек — нет', () {
      final f = write(
        release(
          run: goodRun
              .replaceFirst(
                'fvm dart run msix:create',
                'fvm dart run melos exec --scope=codelab_desktop -- fvm dart run msix:create',
              )
              .replaceFirst(
                '--publisher "\$MSIX_PUBLISHER"',
                '--publisher \$MSIX_PUBLISHER',
              ),
        ),
      );
      final v = releaseMsixDryRunViolations(f, root: root).join('\n');
      expect(v, contains('`melos exec` режет аргументы по пробелам'));
      expect(v, contains('`--publisher` не из переменной'));
    });

    test('cd в apps/codelab_desktop вместо working-directory допустим', () {
      final f = write(
        release(
          cond: "        $_msixIf\n",
          run: goodRun.replaceFirst(
            '          fvm dart run msix:create',
            '          cd apps/codelab_desktop\n          fvm dart run msix:create',
          ),
        ),
      );
      expect(releaseMsixDryRunViolations(f, root: root), isEmpty);
    });

    // add-windows-arm64-release, D6, D11.2: сценарий «msix:create без явной
    // архитектуры» для временного шага `build-desktop`.
    test('без --architecture, с литералом или не из matrix.arch', () {
      final none = write(
        release(run: goodRun.replaceFirst(' --architecture "\$ARCH"', '')),
      );
      expect(
        releaseMsixDryRunViolations(none, root: root),
        contains(contains('нет `--architecture`')),
      );
      final literal = write(
        release(run: goodRun.replaceFirst('"\$ARCH"', 'arm64')),
      );
      expect(
        releaseMsixDryRunViolations(literal, root: root),
        contains(contains('литералом')),
      );
      final noEnv = write(
        release(
          env:
              '        env:\n          MSIX_PUBLISHER: \${{ vars.MSIX_PUBLISHER }}\n'
              '          TARGET: \${{ matrix.target }}\n',
        ),
      );
      expect(
        releaseMsixDryRunViolations(noEnv, root: root),
        contains(contains('не из `matrix.arch`')),
      );
    });

    test('--output-name: TARGET из matrix.target или литерал windows-x64', () {
      final literal = write(
        release(run: goodRun.replaceFirst('-\$TARGET"', '-windows-x64"')),
      );
      expect(releaseMsixDryRunViolations(literal, root: root), isEmpty);
      final wrong = write(
        release(run: goodRun.replaceFirst('-\$TARGET"', '-windows-arm64"')),
      );
      expect(
        releaseMsixDryRunViolations(wrong, root: root),
        contains(contains('--output-name')),
      );
      final badTarget = write(
        release(
          env:
              '        env:\n          MSIX_PUBLISHER: \${{ vars.MSIX_PUBLISHER }}\n'
              '          ARCH: \${{ matrix.arch }}\n'
              '          TARGET: windows-x64\n',
        ),
      );
      expect(
        releaseMsixDryRunViolations(badTarget, root: root),
        contains(contains('`TARGET` из `matrix.target`')),
      );
    });

    test('публикатор прямой подстановкой, env не из vars — нарушения', () {
      final f = write(
        release(
          env: '        env:\n          MSIX_PUBLISHER: CN=X\n',
          run: goodRun.replaceFirst(
            '--publisher "\$MSIX_PUBLISHER"',
            '--publisher "\${{ vars.MSIX_PUBLISHER }}"',
          ),
        ),
      );
      final v = releaseMsixDryRunViolations(f, root: root).join('\n');
      expect(v, contains('не из `vars.MSIX_PUBLISHER`'));
      expect(v, contains('в `run:`'));
    });
  });

  group('секрет не печатается (временные файлы)', () {
    // Сценарий «Секрет не печатается».
    test('secrets. в тексте run: — нарушение', () {
      final f = write(
        _release(
          extraJobs: _signMac.replaceFirst(
            'echo "\$CERT"',
            'echo "\${{ secrets.MACOS_CERTIFICATE_P12_BASE64 }}"',
          ),
        ),
      );
      expect(
        releaseSecretHandlingViolations(f, root: root),
        contains(contains('в тексте `run:`')),
      );
    });

    test('нет шага очистки с always() — нарушение', () {
      final f = write(
        _release(
          extraJobs: _signMac.replaceFirst('        if: always()\n', ''),
        ),
      );
      expect(
        releaseSecretHandlingViolations(f, root: root),
        contains(contains('always()')),
      );
    });
  });

  group('свойства безопасности выпуска (временные файлы)', () {
    test('prepare без cache: false — нарушение', () {
      final f = write(
        _release().replaceFirst(
          "        with:\n          cache: 'false'\n",
          '',
        ),
      );
      expect(
        releaseSafetyViolations(f, root: root),
        contains(contains("без `cache: 'false'`")),
      );
    });

    test('download-artifact по маске pattern: — нарушение', () {
      final f = write(
        _release().replaceFirst(
          'name: build-cli-linux-x64',
          'pattern: build-*',
        ),
      );
      expect(
        releaseSafetyViolations(f, root: root),
        contains(contains('по маске')),
      );
    });

    test('checksums берёт промежуточный артефакт — нарушение', () {
      final f = write(
        _release().replaceFirst(
          'name: build-cli-linux-x64',
          'name: build-cli-macos-arm64',
        ),
      );
      expect(
        releaseSafetyViolations(f, root: root),
        contains(contains('`build-cli-macos-arm64`')),
      );
    });

    test('нет перечня полноты D12 в checksums — нарушение', () {
      final f = write(
        _release(checksums: _checksums.split('      - run: |').first),
      );
      expect(
        releaseSafetyViolations(f, root: root),
        contains(contains('проверке полноты')),
      );
    });

    // add-windows-arm64-release, D5, D11.1; сценарий «Неполный выпуск без
    // arm64»: перечень полноты называет каждый из четырёх ZIP.
    test('в перечне полноты нет имени ZIP — нарушение называет имя', () {
      for (final name in [
        'codelab-app-\$VERSION-windows-x64.zip',
        'codelab-cli-\$VERSION-windows-x64.zip',
        'codelab-app-\$VERSION-windows-arm64.zip',
        'codelab-cli-\$VERSION-windows-arm64.zip',
      ]) {
        final f = write(_release(checksums: _checksums.replaceAll(name, '')));
        expect(
          releaseSafetyViolations(f, root: root),
          contains(contains('нет имени `$name`')),
          reason: name,
        );
      }
    });

    // D13 и D26: к аттестациям и публикации допускается только комплект
    // checksums. Изолированно проверяем выбор входа каждого джоба.
    String downstream(String job, String name, {String step = ''}) {
      final steps =
          '      - uses: actions/download-artifact@$_sha # v4.3.0\n'
          '        with:\n          name: $name\n          path: release\n$step';
      return job == 'publish'
          ? _release(publish: '$_publish$steps')
          : _release(
              extraJobs: '  attest:\n    needs: checksums\n    steps:\n$steps',
            );
    }

    for (final job in ['checksums', 'attest', 'publish']) {
      test('$job отклоняет промежуточные сборки и диагностический MSIX', () {
        for (final name in [
          for (final arch in ['x64', 'arm64']) ...[
            'build-cli-windows-$arch',
            'build-desktop-windows-$arch',
            'build-desktop-windows-$arch-msix',
          ],
        ]) {
          final source = job == 'checksums'
              ? _release(
                  checksums: _checksums.replaceFirst(
                    'build-cli-linux-x64',
                    name,
                  ),
                )
              : downstream(job, name);
          expect(
            releaseSafetyViolations(write(source), root: root),
            contains(contains('`$job` берёт промежуточный артефакт `$name`')),
          );
        }
      });
    }

    for (final job in ['attest', 'publish']) {
      test('$job скачивает только release-files', () {
        final good = downstream(job, 'release-files');
        expect(releaseSafetyViolations(write(good), root: root), isEmpty);
        for (final name in ['', 'pack-windows', 'sign-windows']) {
          final bad = good.replaceFirst(
            'name: release-files',
            name.isEmpty ? '' : 'name: $name',
          );
          expect(
            releaseSafetyViolations(write(bad), root: root),
            contains(contains('`$job` принимает только `release-files`')),
          );
        }
      });

      test('$job не принимает MSIX даже при загрузке release-files', () {
        final step = job == 'attest'
            ? '      - uses: actions/attest-build-provenance@$_sha # v2.0.0\n'
                  '        with:\n          subject-path: release/*.msix\n'
            : '      - run: gh release create "\$TAG" release/*.msix\n';
        final bad = downstream(job, 'release-files', step: step);
        expect(
          releaseSafetyViolations(write(bad), root: root),
          contains(contains('MSIX в `$job`')),
        );
      });
    }

    test('publish без сверки тега и сумм — нарушения', () {
      final f = write(
        _release(
          publish:
              '${_publish.substring(0, _publish.indexOf('    steps:\n'))}'
              '    steps:\n      - run: gh release create\n',
        ),
      );
      final v = releaseSafetyViolations(f, root: root);
      expect(v, contains(contains('не сверяет тег')));
      expect(v, contains(contains('sha256sum -c SHA256SUMS')));
    });

    test('примечание gh attestation verify без джоба attest — нарушение', () {
      final f = write(
        _release().replaceFirst('echo build', 'echo "gh attestation verify x"'),
      );
      expect(
        releaseSafetyViolations(f, root: root),
        contains(contains('без джоба `attest`')),
      );
    });
  });

  // add-windows-arm64-release, D3, D4, D8, D11.3: сценарии «Цель arm64
  // удалена из матрицы» и «Проверка архитектуры удалена».
  group('Windows arm64 в сборке (временные файлы)', () {
    List<String> check({String? cli, String? desktop}) =>
        releaseWindowsArm64Violations(
          write(
            _release(
              buildCli: cli ?? _armCli(),
              buildDesktop: desktop ?? _armDesktop(),
            ),
          ),
          root: root,
        );

    test('верные образцы проходят, образец без матриц — нарушения', () {
      expect(check(), isEmpty);
      // Образец без build-* матриц правило не касается только при отсутствии
      // джоба; здесь джобы есть, поэтому недостающее — нарушения.
      expect(
        releaseWindowsArm64Violations(write(_release()), root: root),
        isNotEmpty,
      );
    });

    test('нет цели windows-arm64 — нарушение называет джоб', () {
      expect(
        check(cli: _armCli(arm: false)),
        contains(allOf(contains('`build-cli`'), contains('windows-arm64'))),
      );
      expect(
        check(desktop: _armDesktop(arm: false)),
        contains(allOf(contains('`build-desktop`'), contains('windows-arm64'))),
      );
    });

    test('os цели arm64 не windows-11-arm', () {
      expect(
        check(cli: _armCli(armOs: 'windows-2022')),
        contains(contains('windows-11-arm')),
      );
      expect(
        check(desktop: _armDesktop(armOs: 'windows-2022')),
        contains(contains('windows-11-arm')),
      );
    });

    test('нет processor-architecture: ARM64 (и arch: arm64 у app)', () {
      expect(
        check(cli: _armCli(armPa: 'AMD64')),
        contains(contains('`processor-architecture: ARM64`')),
      );
      expect(
        check(desktop: _armDesktop(armPa: 'AMD64')),
        contains(contains('`processor-architecture: ARM64`')),
      );
      expect(
        check(desktop: _armDesktop(armArch: 'x64')),
        contains(contains('`arch: arm64`')),
      );
    });

    test('у windows-x64 нет processor-architecture: AMD64', () {
      expect(
        check(cli: _armCli(x64Pa: 'ARM64')),
        contains(allOf(contains('`build-cli`'), contains('AMD64'))),
      );
      expect(
        check(desktop: _armDesktop(x64Pa: '')),
        contains(allOf(contains('`build-desktop`'), contains('AMD64'))),
      );
    });

    test('PROCESSOR_ARCHITECTURE джоба не из матрицы', () {
      expect(
        check(cli: _armCli(envPa: 'ARM64')),
        contains(contains('`PROCESSOR_ARCHITECTURE` джоба')),
      );
      expect(
        check(desktop: _armDesktop(envPa: 'AMD64')),
        contains(contains('`PROCESSOR_ARCHITECTURE` джоба')),
      );
    });

    test('нет шага Windows с проверкой AA64 и 8664', () {
      const onlyArm = "          if (\$m -ne 'AA64') { exit 1 }\n";
      const onlyX64 = "          if (\$m -ne '8664') { exit 1 }\n";
      for (final c in [onlyArm, onlyX64]) {
        expect(
          check(cli: _armCli(check: c)),
          contains(allOf(contains('`build-cli`'), contains('`Machine`'))),
        );
        expect(
          check(desktop: _armDesktop(check: c)),
          contains(allOf(contains('`build-desktop`'), contains('`Machine`'))),
        );
      }
    });

    // Ревью: проверка архитектуры не должна молча отключаться.
    test('continue-on-error у шага проверки — нарушение', () {
      const extra = '        continue-on-error: true\n';
      expect(
        check(cli: _armCli(checkExtra: extra)),
        contains(allOf(contains('`build-cli`'), contains('continue-on-error'))),
      );
      expect(
        check(desktop: _armDesktop(checkExtra: extra)),
        contains(
          allOf(contains('`build-desktop`'), contains('continue-on-error')),
        ),
      );
      expect(
        check(desktop: _armDesktop(msixExtra: extra)),
        contains(contains('continue-on-error')),
      );
    });

    test('произвольное if у шага проверки — нарушение', () {
      const bad = "if: github.event_name == 'push'";
      expect(
        check(cli: _armCli(checkIf: bad)),
        contains(contains('произвольным `if')),
      );
      expect(
        check(desktop: _armDesktop(checkIf: bad)),
        contains(contains('произвольным `if')),
      );
      expect(
        check(desktop: _armDesktop(msixIf: bad)),
        contains(contains('произвольным `if')),
      );
      for (final cond in ['if: always()', _winIf]) {
        expect(check(desktop: _armDesktop(msixIf: cond)), isNotEmpty);
      }
    });

    test('нет шага ProcessorArchitecture с \$env:ARCH в build-desktop', () {
      expect(
        check(desktop: _armDesktop(msixStep: false)),
        contains(
          allOf(contains('`build-desktop`'), contains('ProcessorArchitecture')),
        ),
      );
      // Без `$env:ARCH` шаг не считается проверкой.
      expect(
        check(
          desktop: _armDesktop(
            msix: "          Write-Host 'ProcessorArchitecture'\n",
          ),
        ),
        contains(contains('ProcessorArchitecture')),
      );
    });

    test('литерал build/windows/x64 в build-desktop — нарушение', () {
      expect(
        check(
          desktop: _armDesktop(
            path: 'apps/codelab_desktop/build/windows/x64/runner/Release',
          ),
        ),
        contains(contains('build/windows/x64')),
      );
      // Комментарий с литералом не считается шагом.
      expect(
        check(
          desktop: _armDesktop().replaceFirst(
            '      - name: Каталог Release\n',
            '      # раньше было build/windows/x64\n      - name: Каталог Release\n',
          ),
        ),
        isEmpty,
      );
    });
  });

  group('Подпись macOS и состав выпуска (D8, D13, D19–D22)', () {
    final workflow = File(
      p.join(repoRoot(), '.github', 'workflows', 'release.yml'),
    ).readAsStringSync();

    // Временная копия настоящего джоба позволяет проверить отказ при
    // изменении одного условия, не дублируя граф и секреты в фикстуре.
    void rejects(String job, Pattern original, String replacement) {
      final start = workflow.indexOf('  $job:\n');
      expect(start, greaterThan(0), reason: job);
      final end = workflow.indexOf(RegExp(r'\n  [\w-]+:\n'), start);
      final block = workflow.substring(start, end < 0 ? null : end);
      final mutated = block.replaceFirst(original, replacement);
      expect(mutated, isNot(block), reason: original.toString());
      final file = write(workflow.replaceFirst(block, mutated));
      expect(
        releaseMacosViolations(file, root: root),
        contains(contains('`$job`')),
        reason: original.toString(),
      );
    }

    const mode = 'needs.verify.outputs.macos_signing_mode';
    const signed = "github.event_name == 'push' && $mode == 'signed'";

    test('D19а: выбор только в verify, независимо от Windows', () {
      rejects('verify', 'vars.MACOS_SIGNING_MODE', 'vars.WINDOWS_SIGNING_MODE');
      rejects(
        'verify',
        'steps.signing-modes.outputs.macos_signing_mode',
        'steps.signing-modes.outputs.windows_signing_mode',
      );
      rejects('verify', 'tool/release/signing_modes.dart', 'other.dart');
      rejects('publish', mode, 'vars.MACOS_SIGNING_MODE');
    });

    test('D19а: ошибочный режим или событие не допускают упаковку', () {
      rejects('sign-macos', "$mode == 'unsigned'", "$mode != 'signed'");
      rejects('sign-macos', "$mode == 'dry-run'", 'true');
      rejects('sign-macos', 'macos.sh unsigned', 'macos.sh dry-run');
      rejects('sign-macos', 'macos.sh signed', 'macos.sh unsigned');
      rejects(
        'sign-macos',
        "if: github.event_name == 'push' && $mode == 'unsigned'",
        "if: failure()",
      );
    });

    test('D21: секреты и окружение доступны только для подписанного тега', () {
      rejects(
        'sign-macos',
        "$signed && 'release'",
        "github.event_name == 'push' && 'release'",
      );
      rejects('sign-macos', 'if: $signed', "if: github.event_name == 'push'");
      rejects(
        'sign-macos',
        RegExp('if: $signed(?![\\s\\S]*if: $signed)'),
        'if: always()',
      );
    });

    test('D19а: обязательны проверка CLI и предупреждение Gatekeeper', () {
      rejects('sign-macos', '--version', '--help');
      rejects('publish', 'Gatekeeper', '...');
      rejects('publish', r'Режим подписи macOS: $MACOS_SIGNING_MODE', '...');
      rejects(
        'publish',
        r'if [ "$MACOS_SIGNING_MODE" = "unsigned" ]',
        'if false',
      );
      rejects('publish', "$mode == 'unsigned'", 'true');
      rejects(
        'publish',
        r'MACOS_SIGNING_MODE: ${{ needs.verify.outputs.macos_signing_mode }}',
        'MACOS_SIGNING_MODE: signed',
      );
    });

    test('обрыв сборки, неверный вход или выход запрещены', () {
      rejects('sign-macos', 'build-cli, build-desktop', 'build-cli');
      rejects('sign-macos', 'macos-15', 'ubuntu-24.04');
      for (final name in [
        'build-desktop-macos-universal',
        'build-cli-macos-arm64',
        'sign-macos',
      ]) {
        rejects('sign-macos', 'name: $name', 'name: other');
      }
      rejects('sign-macos', 'path: dist/*', 'path: inputs/*');
      rejects(
        'sign-macos',
        '    steps:',
        '    continue-on-error: true\n    steps:',
      );
    });

    test('в пробном прогоне нет доступа к окружению и секретам', () {
      rejects('sign-macos', RegExp(r'environment: .*'), 'environment: release');
      rejects('sign-macos', "if: github.event_name == 'push'", 'if: always()');
      rejects('sign-macos', '    steps:', r'''    env:
      KEY: ${{ secrets.APPSTORE_KEY_ID }}
    steps:''');
      rejects(
        'sign-macos',
        "if: github.event_name == 'workflow_dispatch'",
        'if: always()',
      );
    });

    test('нет подмены подписи пробной сборкой и пропуска очистки', () {
      const command = 'bash tool/release/macos.sh';
      rejects('sign-macos', '$command signed', '$command dry-run');
      rejects('sign-macos', '$command dry-run', '$command signed');
      rejects('sign-macos', '$command cleanup', 'echo done');
      rejects('sign-macos', 'if: always()', 'if: success()');
      rejects('sign-macos', 'id: checkout-macos', 'id: other');
      rejects('sign-macos', 'tool/release/smoke_agent.dart', 'other.dart');
      rejects('sign-macos', 'missing=1', 'missing=0');
      rejects('sign-macos', 'vars.APPLE_TEAM_ID', 'vars.OTHER');
      rejects(
        'sign-macos',
        'secrets.MACOS_CERTIFICATE_PASSWORD',
        'secrets.OTHER',
      );
    });

    test('checksums требует успеха подписи и все три файла из sign-macos', () {
      for (final bypass in ["'skipped'", "'failure'", "'success' || true"]) {
        rejects(
          'checksums',
          "needs.sign-macos.result == 'success'",
          "needs.sign-macos.result == $bypass",
        );
      }
      rejects('checksums', 'name: sign-macos', 'name: build-cli-macos-arm64');
      rejects(
        'checksums',
        'stage artifacts/sign-macos',
        'stage artifacts/build-cli-macos-arm64',
      );
      for (final name in [
        r'CodeLab-$VERSION-macos-universal.dmg',
        r'codelab-$VERSION-macos-arm64',
        r'codelab-agent-$VERSION-macos-arm64',
      ]) {
        rejects('checksums', name, 'other');
      }
    });

    test('checksums не должен допускать ошибки', () {
      rejects(
        'checksums',
        '    steps:',
        '    continue-on-error: true\n    steps:',
      );
    });
  });

  group('Режим подписи Windows (D8, D20)', () {
    // Проверяем копии рабочего графа. Если имя шага изменилось, мутация
    // обязана действительно изменить YAML, иначе тест даёт ложный успех.
    final workflow = File(
      p.join(repoRoot(), '.github', 'workflows', 'release.yml'),
    ).readAsStringSync();

    void rejects(String original, String replacement, String job) {
      final changed = workflow.replaceFirst(original, replacement);
      expect(changed != workflow, isTrue, reason: original);
      expect(
        releaseWindowsModeViolations(write(changed), root: root),
        contains(contains("`$job`")),
        reason: original,
      );
    }

    test('диагностический MSIX запрещён в перечне полноты', () {
      const name = r'codelab-app-$VERSION-windows-arm64.zip';
      final sample = _checksums.replaceFirst(name, '$name $name.msix');
      expect(
        releaseSafetyViolations(write(_release(checksums: sample)), root: root),
        contains(contains('MSIX')),
      );
    });

    test('без выбора режима и ветвей упаковки выпуск недопустим', () {
      expect(
        releaseWindowsModeViolations(write(_release()), root: root),
        contains(contains('windows_signing_mode')),
      );
    });

    test('источник режима и запрет неподдерживаемой подписи', () {
      rejects('tool/release/signing_modes.dart', 'other.dart', 'verify');
      rejects(
        "steps.signing-modes.outputs.windows_signing_mode == 'signed'",
        'false',
        'verify',
      );
      rejects('vars.WINDOWS_SIGNING_MODE', 'vars.OTHER', 'verify');
    });

    test('упаковка без окружения, секретов, OIDC и перехода при сбое', () {
      const job = '  pack-windows:\n';
      for (final addition in [
        '    environment: release',
        r'    env: { TOKEN: ${{ secrets.TOKEN }} }',
        '    permissions:\n      id-token: write',
        '    continue-on-error: true',
      ]) {
        rejects(job, '$job$addition\n', 'pack-windows');
      }
    });

    test('ошибка или пропуск выбранной ветки не открывают checksums', () {
      for (final job in [
        'verify',
        'build-cli',
        'build-desktop',
        'pack-windows',
      ]) {
        rejects(
          "needs.$job.result == 'success'",
          "needs.$job.result != 'failure'",
          'checksums',
        );
      }
      rejects("needs.sign-windows.result == 'skipped'", 'true', 'checksums');
      rejects("needs.pack-windows.result == 'skipped'", 'true', 'checksums');
    });

    test('нельзя подменить архитектуру и архивы в pack-windows', () {
      rejects(
        'name: build-cli-windows-arm64\n          path: inputs/',
        'name: build-cli-windows-x64\n          path: inputs/',
        'pack-windows',
      );
      rejects('path: dist/*.zip', 'path: dist/*', 'pack-windows');
    });

    test('checksums не может взять архивы чужого джоба', () {
      rejects(
        'name: pack-windows\n          path: artifacts/',
        'name: sign-windows\n          path: artifacts/',
        'checksums',
      );
    });

    test('MSIX не меняет каталог Release до загрузки для ZIP', () {
      final path = workflow.indexOf(
        r'path: apps/codelab_desktop/build/windows/${{ matrix.arch }}/runner/Release/',
      );
      expect(path, greaterThan(0));
      final start = workflow.lastIndexOf(
        '      - uses: actions/upload-artifact@',
        path,
      );
      final end = workflow.indexOf('\n      - ', path);
      expect(end, greaterThan(path));
      final raw = workflow.substring(start, end);
      final removed = workflow.replaceFirst(raw, '');
      final create = removed.indexOf('fvm dart run msix:create');
      final next = removed.indexOf('\n      - ', create);
      expect(next, greaterThan(create));
      final moved = removed.replaceRange(next, next, '\n$raw');
      expect(
        releaseWindowsModeViolations(write(moved), root: root),
        contains(contains('Release')),
      );
    });

    test('создание, проверка и загрузка MSIX только в dry-run', () {
      final steps = _msixIf.allMatches(workflow).toList();
      expect(steps, hasLength(3));
      for (final step in steps) {
        final changed = workflow.replaceRange(step.start, step.end, _winIf);
        expect(
          releaseWindowsModeViolations(write(changed), root: root),
          contains(contains('MSIX')),
        );
      }
    });

    test('нельзя скрывать предупреждение о неподписанной сборке', () {
      rejects('SmartScreen', '...', 'publish');
    });

    test('публикация требует успешного checksums без обхода', () {
      const passed = "needs.checksums.result == 'success'";
      for (final bypass in [
        "needs.checksums.result == 'skipped'",
        "needs.checksums.result == 'failure'",
        "($passed || true)",
      ]) {
        const prefix = "needs.verify.result == 'success' && ";
        rejects('$prefix$passed', '$prefix$bypass', 'publish');
      }
    });
  });

  group('настоящий release.yml', () {
    late File file;

    setUp(() {
      file = File(p.join(repoRoot(), '.github', 'workflows', 'release.yml'));
      expect(
        file.existsSync(),
        isTrue,
        reason: 'нет .github/workflows/release.yml (задача 2.7)',
      );
    });

    // Сценарий «Форма workflow выпуска».
    test('форма workflow выпуска', () {
      expect(releaseEventsViolations(file, root: repoRoot()), isEmpty);
      expect(releaseJobsViolations(file, root: repoRoot()), isEmpty);
      expect(releasePermissionsViolations(file, root: repoRoot()), isEmpty);
      expect(releaseSecretScopeViolations(file, root: repoRoot()), isEmpty);
    });

    // Ревью 2б: промежуточные артефакты не копируются, prepare без кэша,
    // publish сверяет тег и суммы.
    test('свойства безопасности выпуска', () {
      expect(releaseSafetyViolations(file, root: repoRoot()), isEmpty);
    });

    test('подпись macOS, пробный DMG и полнота выпуска', () {
      expect(releaseMacosViolations(file, root: repoRoot()), isEmpty);
    });

    test('единый режим подписи Windows и выбор ZIP', () {
      expect(releaseWindowsModeViolations(file, root: repoRoot()), isEmpty);
    });

    test('MSIX без тестового сертификата (если есть шаг msix:create)', () {
      expect(releaseMsixViolations(file, root: repoRoot()), isEmpty);
    });

    // add-windows-arm64-release, задача 1.3: цели, архитектура и проверка
    // `Machine` в обоих джобах сборки.
    test('Windows arm64 в сборке (build-desktop и build-cli)', () {
      expect(releaseWindowsArm64Violations(file, root: repoRoot()), isEmpty);
    });

    // Задача 2.9: шаг упаковки MSIX обязателен в build-desktop.
    test('MSIX в build-desktop без подписи и сертификата', () {
      expect(releaseMsixDryRunViolations(file, root: repoRoot()), isEmpty);
    });

    test('секрет не печатается (если есть подписывающие джобы)', () {
      expect(releaseSecretHandlingViolations(file, root: repoRoot()), isEmpty);
    });
  });
}
