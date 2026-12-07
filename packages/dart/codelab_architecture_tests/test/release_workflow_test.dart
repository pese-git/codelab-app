// Сторож workflow выпуска: требования `release-pipeline` «Workflow выпуска»,
// «Артефакты выпуска» (параметры `msix:create`), «Подпись и нотаризация
// артефактов» (секреты через `env:`, очистка), «Аттестации происхождения»
// (права) — change `harden-ci-and-add-release-pipeline`, D4, D8, D9, D15,
// D21, задача 2.6.
//
// Почему сторож: выпуск подписывает и публикует артефакты, а секрет не в
// том джобе или событие `pull_request` ломают цепочку поставки молча.
//
// Негативные пути идут на временных файлах, а не на настоящем workflow.
// Правила `msix:create` и обращения с секретами условные («если есть такой
// джоб или шаг»): их джобы появятся в 2.9–2.10, и до тех пор правила
// выполняются пустым множеством шагов. Свойства безопасности (ревью 2б):
// `prepare` без кэша, артефакты по явным именам, проверка тега и сумм.
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/release_workflow.dart';
import 'support/repo_root.dart';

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

/// Образец `checksums`: явные имена артефактов и перечень полноты D12.
const _checksums =
    '  checksums:\n'
    '    needs: [build-cli, build-desktop]\n'
    '    runs-on: ubuntu-24.04\n'
    '    steps:\n'
    '      - uses: actions/download-artifact@$_sha # v4.3.0\n'
    '        with:\n          name: build-cli-linux-x64\n          path: artifacts/x\n'
    '      - run: |\n'
    '          for n in codelab-app-\$VERSION-windows-x64.msix \\\n'
    '            CodeLab-\$VERSION-macos-universal.dmg codelab-app-\$VERSION-windows-x64.zip \\\n'
    '            codelab-cli-\$VERSION-windows-x64.zip codelab-app_\${VERSION}_amd64.deb \\\n'
    '            codelab-app-\$VERSION-linux-x64.tar.gz; do echo \$n; done\n';

/// Минимально верный образец workflow выпуска (фаза 2б: `verify`,
/// `build-cli`, `build-desktop`, `checksums`, `publish`) плюс добавки джобов.
String _release({
  String on = "  push:\n    tags: ['v*']\n  workflow_dispatch:\n",
  String extraJobs = '',
  String publish = _publish,
  String checksums = _checksums,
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
    '  build-cli:\n'
    '    needs: verify\n'
    '    runs-on: ubuntu-22.04\n'
    '    steps:\n'
    '      - uses: ./.github/actions/prepare\n        with:\n          cache: \'false\'\n'
    '      - run: echo build\n'
    '  build-desktop:\n'
    '    needs: verify\n'
    '    runs-on: macos-15\n'
    '    steps:\n      - run: echo desktop\n'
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

  group('образец (временные файлы)', () {
    test('минимально верный образец проходит все правила', () {
      final f = write(
        _release(
          extraJobs: _signMac,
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
      // attest в файле нет (фаза 3): зависимость от него не требуется.
      expect(v, isNot(contains(contains('от `attest`'))));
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

    test('верный вызов через env и напрямую проходит', () {
      final viaEnv = write(
        _release(
          extraJobs: sign(
            r'fvm dart run msix:create --build-windows false --sign-msix false --publisher "$MSIX_PUBLISHER"',
            env:
                '        env:\n          MSIX_PUBLISHER: \${{ vars.MSIX_PUBLISHER }}\n',
          ),
        ),
      );
      expect(releaseMsixViolations(viaEnv, root: root), isEmpty);
      final direct = write(
        _release(
          extraJobs: sign(
            'fvm dart run msix:create --build-windows false --sign-msix false --publisher \${{ vars.MSIX_PUBLISHER }}',
          ),
        ),
      );
      expect(releaseMsixViolations(direct, root: root), isEmpty);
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

    test('msix:create вне sign-windows — нарушение', () {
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
        '            if [ "\$EVENT" = "push" ]; then\n'
        '              echo "::error::Не задана переменная репозитория MSIX_PUBLISHER"\n'
        '              exit 1\n'
        '            fi\n'
        '            MSIX_PUBLISHER="CN=CodeLab Dry Run"\n'
        '          fi\n'
        '          fvm dart run msix:create '
        '--build-windows false --sign-msix false --publisher "\$MSIX_PUBLISHER" '
        '--output-name "codelab-app-\$VERSION-windows-x64" --output-path "\$GITHUB_WORKSPACE/dist"\n';

    String release({
      String run = goodRun,
      String cond =
          "        if: runner.os == 'Windows'\n"
          '        working-directory: apps/codelab_desktop\n',
      String env =
          '        env:\n          MSIX_PUBLISHER: \${{ vars.MSIX_PUBLISHER }}\n'
          '          EVENT: \${{ github.event_name }}\n',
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
        '::error::',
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
          cond: "        if: runner.os == 'Windows'\n",
          run: goodRun.replaceFirst(
            '          fvm dart run msix:create',
            '          cd apps/codelab_desktop\n          fvm dart run msix:create',
          ),
        ),
      );
      expect(releaseMsixDryRunViolations(f, root: root), isEmpty);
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
      expect(v, contains('EVENT'));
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

    test('MSIX без тестового сертификата (если есть шаг msix:create)', () {
      expect(releaseMsixViolations(file, root: repoRoot()), isEmpty);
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
