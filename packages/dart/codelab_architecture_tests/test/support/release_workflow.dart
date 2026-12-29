// Правила workflow выпуска `.github/workflows/release.yml` как функции над
// `WorkflowLines`.
//
// Почему отдельный файл: тест `release_workflow_test.dart` проверяет и
// временные образцы (негативные пути), и настоящий `release.yml`; правила
// общие, как в `workflow_hygiene.dart`. Выпуск подписывает и публикует
// артефакты, поэтому ошибка формы (секрет не в том джобе, событие
// `pull_request`, право записи не у того джоба) — риск цепочки поставки
// (change `harden-ci-and-add-release-pipeline`, D4, D8, D9, D15, D21;
// требования `release-pipeline` «Workflow выпуска», «Артефакты выпуска»,
// «Подпись и нотаризация артефактов», «Аттестации происхождения»).
//
// Для чего: каждая функция возвращает строки `путь:номер: правило: …`;
// пустой список — правило выполнено. Правила, относящиеся к ещё не
// реализованным джобам (`site-deploy`), проверяются только у
// джобов, которые есть в файле; обязательны `verify`, `build-cli`,
// `build-desktop`, `sign-macos`, обе ветки Windows, `checksums`, `attest`, `publish`.
//
// Как использовать: `releaseXxxViolations(File, root: …)` для одного файла.
import 'dart:io';

import 'package:path/path.dart' as p;

import 'workflow_lines.dart';

/// Правило событий выпуска (D9).
const releaseEventsRule =
    'события выпуска: только теги v* и ручной запуск (D9)';

/// Правило формы джобов выпуска (D8).
const releaseJobsRule = 'форма джобов выпуска (D8)';

/// Правило прав токена выпуска (D4).
const releasePermissionsRule = 'права записи только у своих джобов (D4)';

/// Правило области секретов и окружения (D21).
const releaseSecretScopeRule =
    'секреты и окружение release только у своих джобов (D21)';

/// Правило параметров `msix:create` (D20).
const releaseMsixRule = 'msix:create без тестового сертификата (D20)';

/// Правило диагностической упаковки MSIX в `build-desktop` (задача 2.9, D20, D21).
const releaseMsixDryRunRule =
    'MSIX в build-desktop без подписи, публикатор из vars (D20, 2.9)';

/// Правило цели Windows arm64 в сборке (add-windows-arm64-release, D3, D4,
/// D8, D11.3).
const releaseWindowsArm64Rule = 'Windows arm64 в сборке (D3, D4, D8)';

/// Правило обращения с секретами в подписывающих джобах (D21).
const releaseSecretHandlingRule = 'секрет через env: и очистка always() (D21)';

/// Джобы, которым D21 разрешает ссылки `secrets.*` (кроме `GITHUB_TOKEN`).
const secretJobs = {'sign-macos', 'sign-windows', 'site-deploy'};

/// Джобы, которым разрешено объявлять окружение `release` (D21, D14).
const environmentJobs = {
  'sign-macos',
  'sign-windows',
  'site-deploy',
  'publish',
};

/// Права записи по джобам (D4): ключ — джоб, значение — допустимые права
/// `<ключ>: write`. Всё остальное с `write` — нарушение.
const releaseWriteGrants = <String, Set<String>>{
  'publish': {'contents'},
  'attest': {'id-token', 'attestations'},
  'site-deploy': {'id-token', 'attestations'},
  'sign-windows': {'id-token'},
};

/// Правило свойств безопасности выпуска (D8, D14, D21).
const releaseSafetyRule = 'свойства безопасности выпуска (D8, D14, D21)';

/// Общий граф D8 и D26. Ветви подписи проверяются отдельно по D19а и D20.
const requiredReleaseJobs = [
  'verify',
  'build-cli',
  'build-desktop',
  'checksums',
  'attest',
  'publish',
];

/// Артефакты сборки, которые `checksums` НЕ ДОЛЖЕН брать в выпуск: итоговыми
/// их делают `sign-*` (D8), а сборка отдаёт неподписанное или ad-hoc.
const intermediateArtifacts = {
  'build-desktop-windows-x64-msix',
  'build-desktop-windows-arm64-msix',
  'build-cli-macos-arm64',
  'build-cli-windows-x64',
  'build-desktop-windows-x64',
  'build-desktop-macos-universal',
  // add-windows-arm64-release, D5, D11.1: входы `sign-windows`, как у x64.
  'build-cli-windows-arm64',
  'build-desktop-windows-arm64',
};

/// Фрагменты имён D12, которые `checksums` обязан сверять по перечню
/// ожидаемых файлов выпуска (проверка полноты).
const expectedReleaseNameParts = [
  'macos-universal.dmg',
  'codelab-app-\$VERSION-windows-x64.zip',
  'codelab-cli-\$VERSION-windows-x64.zip',
  // add-windows-arm64-release, D5, D11.1: полный перечень включает arm64.
  'codelab-app-\$VERSION-windows-arm64.zip',
  'codelab-cli-\$VERSION-windows-arm64.zip',
  'amd64.deb',
  'linux-x64.tar.gz',
];

/// Джобы, которые идут только для события `push` тега (D9).
const pushOnlyJobs = ['publish', 'attest', 'site-deploy'];

/// Нарушения событий: допустимы только `push` с `tags: [v*]` без `branches`
/// и `workflow_dispatch`; `pull_request`, `schedule` и прочее — нарушение,
/// сообщение называет событие (сценарий «Выпуск не идёт на pull request»).
List<String> releaseEventsViolations(File file, {required String root}) {
  final rel = p.relative(file.path, from: root);
  final wf = WorkflowLines.read(file);
  final result = <String>[];
  const allowed = {'push', 'workflow_dispatch'};
  final at = wf.topLevelLine('on') ?? 1;
  for (final e in wf.events) {
    if (!allowed.contains(e)) {
      result.add('$rel:$at: $releaseEventsRule: недопустимое событие `$e`');
    }
  }
  if (!wf.events.contains('push')) {
    result.add('$rel:$at: $releaseEventsRule: нет события `push`');
  }
  if (!wf.events.contains('workflow_dispatch')) {
    result.add('$rel:$at: $releaseEventsRule: нет `workflow_dispatch`');
  }
  if (wf.onBranches.isNotEmpty) {
    result.add('$rel:$at: $releaseEventsRule: `push` веток (branches)');
  }
  final onCode = _onLines(wf);
  final tagsAt = onCode.indexWhere((l) => l.startsWith('tags:'));
  final tagsText = tagsAt < 0 ? '' : onCode.skip(tagsAt).join(' ');
  if (!RegExp(r'''['"]?v\*['"]?''').hasMatch(tagsText)) {
    result.add('$rel:$at: $releaseEventsRule: нет `tags: [v*]` у `push`');
  }
  return result;
}

/// Нарушения формы джобов: обязательные джобы, `runs-on` без `-latest`,
/// concurrency без `cancel-in-progress`, нет тестов app на устройстве,
/// порядок `needs`, условие `push` у публикующих джобов, `actions: read`
/// у `verify`.
List<String> releaseJobsViolations(File file, {required String root}) {
  final rel = p.relative(file.path, from: root);
  final wf = WorkflowLines.read(file);
  final jobs = {for (final j in wf.jobs) j.id: j};
  final result = <String>[];
  for (final id in requiredReleaseJobs) {
    if (!jobs.containsKey(id)) {
      result.add('$rel:1: $releaseJobsRule: нет джоба `$id`');
    }
  }
  for (final (i, l) in wf.lines.indexed) {
    final code = l.split('#').first;
    if (RegExp(r'(ubuntu|macos|windows)-latest').hasMatch(code)) {
      result.add('$rel:${i + 1}: $releaseJobsRule: образ `-latest` без версии');
    }
    if (code.contains('test:e2e:app')) {
      result.add('$rel:${i + 1}: $releaseJobsRule: тест app на устройстве');
    }
  }
  final concurrencyAt = wf.topLevelLine('concurrency') ?? 1;
  final group = wf.topLevelValue('concurrency', 'group');
  if (group == null || !group.contains('github.ref')) {
    result.add(
      '$rel:$concurrencyAt: $releaseJobsRule: у concurrency нет группы по ref',
    );
  } else if (!group.contains('github.run_id')) {
    result.add(
      '$rel:$concurrencyAt: $releaseJobsRule: группа без `github.run_id` для ручного запуска',
    );
  }
  final cancel = wf.topLevelValue('concurrency', 'cancel-in-progress');
  if (cancel != null && cancel != 'false') {
    result.add(
      '$rel:$concurrencyAt: $releaseJobsRule: `cancel-in-progress` у выпуска',
    );
  }
  final verify = jobs['verify'];
  if (verify != null && !_data(verify.permissions).contains('actions: read')) {
    result.add(
      '$rel:${verify.line}: $releaseJobsRule: у `verify` нет `actions: read`',
    );
  }
  for (final id in pushOnlyJobs) {
    final job = jobs[id];
    if (job == null) continue;
    final cond = _jobKey(job, 'if') ?? '';
    if (!RegExp(r'''github\.event_name\s*==\s*['"]push['"]''').hasMatch(cond)) {
      result.add(
        '$rel:${job.line}: $releaseJobsRule: у `$id` нет условия `github.event_name == \'push\'`',
      );
    }
  }
  // Порядок: сборка после verify, подпись после сборки, checksums после всех,
  // publish после checksums и attest (D8).
  final builds = [
    for (final id in jobs.keys)
      if (id.startsWith('build-')) id,
  ];
  final signs = [
    for (final id in jobs.keys)
      if (id.startsWith('sign-')) id,
  ];
  final requiredNeeds = <String, List<String>>{
    for (final b in builds) b: ['verify'],
    for (final s in signs) s: builds,
    if (jobs.containsKey('checksums')) 'checksums': [...builds, ...signs],
    if (jobs.containsKey('attest')) 'attest': ['checksums'],
    if (jobs.containsKey('publish')) 'publish': ['checksums', 'attest'],
  };
  requiredNeeds.forEach((id, deps) {
    final job = jobs[id]!;
    final needs = _needs(job);
    for (final d in deps) {
      if (!needs.contains(d)) {
        result.add(
          '$rel:${job.line}: $releaseJobsRule: `$id` не зависит от `$d` (needs)',
        );
      }
    }
  });
  final attest = jobs['attest'];
  if (attest != null) {
    final at = '$rel:${attest.line}: $releaseJobsRule: `attest`';
    if (_condition(_jobKey(attest, 'if')) !=
            "!cancelled()&&github.event_name=='push'&&needs.checksums.result=='success'" ||
        _jobKey(attest, 'continue-on-error') != null) {
      result.add('$at требует push, успешного checksums и отсутствия отмены');
    }
    if (!_attestationSteps(attest)) {
      result.add(
        '$at должен проверить release-files и аттестовать файлы из SHA256SUMS',
      );
    }
    if (_publishMissingVerification(jobs['publish'])) {
      result.add(
        '$at требует инструкции gh attestation verify в примечании выпуска',
      );
    }
  }
  return result;
}

// D14. Учитываем только текст внутри блока записи notes.md. В том же
// шаге могут быть диагностические echo, которые читатель выпуска не увидит.
bool _publishMissingVerification(WorkflowJob? publish) {
  if (publish == null) return false;
  for (final step in publish.steps) {
    if (step.text('run') == null) continue;
    final lines = step.body.map((line) => line.trim()).toList();
    final start = lines.indexOf(r'cat >> "$RUNNER_TEMP/notes.md" <<NOTE');
    if (start < 0) continue;
    final end = lines.indexOf('NOTE', start + 1);
    if (end > start &&
        lines
            .sublist(start + 1, end)
            .any(
              (line) => line.contains(
                r'gh attestation verify <файл> --repo $GITHUB_REPOSITORY',
              ),
            )) {
      return false;
    }
  }
  return true;
}

// D26. Загружаем манифест только из текущего запуска. Дополнительные
// входы download-artifact (например, run-id) могут подменить источник.
// Внешние actions закрепляет общий pinViolations (D2).
bool _attestationSteps(WorkflowJob job) {
  final steps = job.steps;
  if (steps.length != 3 ||
      steps.any(
        (step) =>
            step.text('if') != null || step.text('continue-on-error') != null,
      )) {
    return false;
  }
  final [download, verify, attest] = steps;
  bool action(WorkflowStep step, String name, String inputs) {
    final target = step.uses?.target;
    return target != null &&
        target.startsWith('actions/$name@') &&
        step.text('with') == inputs;
  }

  return action(
        download,
        'download-artifact',
        'name: release-files path: release',
      ) &&
      verify.text('run') == 'cd release && sha256sum -c SHA256SUMS' &&
      action(
        attest,
        'attest-build-provenance',
        'subject-checksums: release/SHA256SUMS create-storage-record: false',
      );
}

/// Нарушения прав записи: `permissions:` верхнего уровня — только
/// `contents: read`; `write` — по таблице [releaseWriteGrants]; `write-all`
/// запрещён везде (сценарий «Права аттестации только у attest»).
List<String> releasePermissionsViolations(File file, {required String root}) {
  final rel = p.relative(file.path, from: root);
  final wf = WorkflowLines.read(file);
  final result = <String>[];
  final topAt = wf.topLevelLine('permissions') ?? 1;
  if (_data(wf.topLevelBlock('permissions')).join('|') != 'contents: read') {
    result.add(
      '$rel:$topAt: $releasePermissionsRule: верхний уровень — только `contents: read`',
    );
  }
  for (final job in wf.jobs) {
    if (job.id == 'attest' &&
        !_data(
          job.permissions,
        ).toSet().containsAll(['id-token: write', 'attestations: write'])) {
      result.add(
        '$rel:${job.line}: $releasePermissionsRule: `attest` требует id-token: write и attestations: write',
      );
    }
    final grants = releaseWriteGrants[job.id] ?? const <String>{};
    for (final l in _data(job.permissions)) {
      if (l.contains('write-all')) {
        result.add(
          '$rel:${job.line}: $releasePermissionsRule: `write-all` в `${job.id}`',
        );
      } else if (RegExp(r'^([a-z-]+):\s*write$').firstMatch(l) case final m?) {
        if (!grants.contains(m.group(1))) {
          result.add(
            '$rel:${job.line}: $releasePermissionsRule: `${m.group(1)}: write` в `${job.id}`',
          );
        }
      }
    }
  }
  return result;
}

/// Нарушения области секретов: `secrets.*` (кроме `GITHUB_TOKEN`) только в
/// [secretJobs]; окружение — только у [environmentJobs] и содержит `release`
/// (сценарий «Секрет вне подписывающего джоба»; сообщение называет джоб и
/// секрет).
List<String> releaseSecretScopeViolations(File file, {required String root}) {
  final rel = p.relative(file.path, from: root);
  final wf = WorkflowLines.read(file);
  final jobs = wf.jobs;
  final result = <String>[];
  for (final (i, l) in wf.lines.indexed) {
    final owner = jobs
        .where((j) => i + 1 >= j.line && i + 1 <= j.line + j.body.length)
        .map((j) => j.id)
        .firstOrNull;
    for (final m in RegExp(
      r'secrets\.([A-Za-z0-9_]+)',
    ).allMatches(l.split('#').first)) {
      final name = m.group(1)!;
      if (name == 'GITHUB_TOKEN' || secretJobs.contains(owner)) continue;
      result.add(
        '$rel:${i + 1}: $releaseSecretScopeRule: секрет `$name` в ${owner == null ? 'верхнем уровне файла' : 'джобе `$owner`'}',
      );
    }
  }
  for (final job in jobs) {
    final env = job.environment;
    if (env == null) {
      if (environmentJobs.contains(job.id) &&
          job.id != 'site-deploy' &&
          !_disabledSigner(job)) {
        result.add(
          '$rel:${job.line}: $releaseSecretScopeRule: у `${job.id}` нет окружения `release`',
        );
      }
    } else if (!environmentJobs.contains(job.id)) {
      result.add(
        '$rel:${job.line}: $releaseSecretScopeRule: окружение `$env` у `${job.id}`',
      );
    } else if (!env.contains('release')) {
      result.add(
        '$rel:${job.line}: $releaseSecretScopeRule: окружение `${job.id}` не `release`',
      );
    }
  }
  return result;
}

/// Нарушения свойств безопасности выпуска (ревью фазы 2б):
/// - каждый вызов `prepare` в `release.yml` — с `cache: 'false'` (кэш,
///   записанный другим workflow, не должен попасть в подписываемую сборку);
/// - без скачивания всех артефактов или маски `pattern:`, в `checksums` без
///   промежуточных сборок, в `attest` и `publish` только `release-files`;
/// - MSIX остаётся диагностическим артефактом запуска (D20);
/// - `checksums` сверяет полноту выпуска по перечню D12
///   ([expectedReleaseNameParts]);
/// - `publish` сверяет тег с `github.sha` и проверяет `SHA256SUMS`;
/// - абзац `gh attestation verify` только вместе с джобом `attest`.
List<String> releaseSafetyViolations(File file, {required String root}) {
  final rel = p.relative(file.path, from: root);
  final wf = WorkflowLines.read(file);
  final jobs = {for (final j in wf.jobs) j.id: j};
  final result = <String>[];
  String unquote(String? v) => (v ?? '').replaceAll(RegExp('''["']'''), '');
  for (final job in wf.jobs) {
    final finalStage = job.id == 'attest' || job.id == 'publish';
    for (final step in job.steps) {
      final at = '$rel:${step.line}: $releaseSafetyRule';
      if (finalStage &&
          _data(
            step.body,
          ).any((line) => line.toLowerCase().contains('.msix'))) {
        result.add('$at: MSIX в `${job.id}`');
      }
      final u = step.uses;
      if (u == null) continue;
      if (u.target == './.github/actions/prepare' &&
          unquote(step.withValue('cache')) != 'false') {
        result.add("$at: `prepare` в `${job.id}` без `cache: 'false'`");
      }
      if (u.target.startsWith('actions/download-artifact@')) {
        if (step.withValue('pattern') != null) {
          result.add(
            '$at: `download-artifact` по маске `pattern:` (`${job.id}`)',
          );
        }
        final name = unquote(step.withValue('name'));
        if ((finalStage || job.id == 'checksums') &&
            intermediateArtifacts.contains(name)) {
          result.add('$at: `${job.id}` берёт промежуточный артефакт `$name`');
        } else if (finalStage && name != 'release-files') {
          result.add('$at: `${job.id}` принимает только `release-files`');
        } else if (name.isEmpty) {
          result.add('$at: `download-artifact` без явного имени в `${job.id}`');
        }
      }
    }
  }
  final checksums = jobs['checksums'];
  if (checksums != null) {
    final run = checksums.steps.map((s) => s.text('run') ?? '').join('\n');
    if (run.toLowerCase().contains('.msix')) {
      result.add(
        '$rel:${checksums.line}: $releaseSafetyRule: MSIX в проверке полноты',
      );
    }
    for (final part in expectedReleaseNameParts) {
      if (!run.contains(part)) {
        result.add(
          '$rel:${checksums.line}: $releaseSafetyRule: в проверке полноты `checksums` нет имени `$part`',
        );
      }
    }
    if (RegExp(r'artifacts/((build|sign)-)?\*').hasMatch(run)) {
      result.add(
        '$rel:${checksums.line}: $releaseSafetyRule: `checksums` копирует артефакты по маске',
      );
    }
  }
  final publish = jobs['publish'];
  if (publish != null) {
    final run = publish.steps.map((s) => s.text('run') ?? '').join('\n');
    final shaEnv = publish.steps.any(
      (s) => (s.body.join('\n')).contains('github.sha'),
    );
    if (!run.contains('git/ref/tags') || !shaEnv) {
      result.add(
        '$rel:${publish.line}: $releaseSafetyRule: `publish` не сверяет тег с `github.sha`',
      );
    }
    if (!run.contains('sha256sum -c SHA256SUMS')) {
      result.add(
        '$rel:${publish.line}: $releaseSafetyRule: `publish` не проверяет `sha256sum -c SHA256SUMS`',
      );
    }
  }
  final code = [for (final l in wf.lines) l.split('#').first].join('\n');
  if (code.contains('gh attestation verify') && !jobs.containsKey('attest')) {
    result.add(
      '$rel:1: $releaseSafetyRule: примечание про `gh attestation verify` без джоба `attest`',
    );
  }
  return result;
}

/// Нарушения параметров `msix:create`: условие «если есть такой шаг».
///
/// Вызов допустим только в `build-desktop` и содержит `--build-windows false`,
/// `--sign-msix false` и `--publisher` со значением из `vars.MSIX_PUBLISHER`:
/// прямо `${{ vars.MSIX_PUBLISHER }}` или переменная `env:` шага, значение
/// которой — это выражение (в `run:` выражения запрещены правилом D4).
/// Без шага `msix:create` (до фазы 2б) нарушений нет.
List<String> releaseMsixViolations(File file, {required String root}) {
  final rel = p.relative(file.path, from: root);
  final result = <String>[];
  for (final job in WorkflowLines.read(file).jobs) {
    for (final step in job.steps) {
      final run = step.text('run');
      if (run == null || !run.contains('msix:create')) continue;
      final at = '$rel:${step.line}: $releaseMsixRule';
      if (job.id != 'build-desktop') {
        result.add('$at: `msix:create` в `${job.id}`, а не в `build-desktop`');
      }
      if (!RegExp(r'--build-windows\s+false\b').hasMatch(run)) {
        result.add('$at: нет `--build-windows false`');
      }
      if (!RegExp(r'--sign-msix\s+false\b').hasMatch(run)) {
        result.add('$at: нет `--sign-msix false`');
      }
      final m = RegExp(
        r'''--publisher\s+["']?(?:(\$\{\{\s*vars\.MSIX_PUBLISHER\s*\}\})|\$\{?(\w+)\}?|\$env:(\w+))''',
      ).firstMatch(run);
      final viaEnv = m?.group(2) ?? m?.group(3);
      final fromVars =
          m?.group(1) != null ||
          (viaEnv != null &&
              (step.envValue(viaEnv) ?? '').contains('vars.MSIX_PUBLISHER'));
      if (!fromVars) {
        result.add('$at: `--publisher` не из `vars.MSIX_PUBLISHER`');
      }
      final arch = _architectureViolation(step, run);
      if (arch != null) result.add('$at: $arch');
    }
  }
  return result;
}

/// Нарушение флага `--architecture` у `msix:create` или `null`
/// (add-windows-arm64-release, D6, D11.2).
///
/// Почему: у пакета `msix` по умолчанию `x64`, и без флага arm64-цель
/// упакует не тот каталог (факт 4). Значение — переменная шага (`"$ARCH"`);
/// литерал `x64`/`arm64` запрещён. Архитектура приходит из матрицы.
String? _architectureViolation(WorkflowStep step, String run) {
  final m = RegExp(r'--architecture(?:\s+(\S+))?').firstMatch(run);
  if (m == null) return 'нет `--architecture` (D6)';
  final value = (m.group(1) ?? '').replaceAll(RegExp('''["']'''), '');
  final v = RegExp(r'^\$\{?(\w+)\}?$').firstMatch(value);
  if (v == null) {
    return '`--architecture` с литералом `$value` вместо переменной шага '
        'из `matrix.arch` (D6)';
  }
  final env = step.envValue(v.group(1)!);
  if (env == null || !env.contains('matrix.arch')) {
    return '`--architecture` не из `matrix.arch`: у шага нет '
        '`env: ${v.group(1)}: \${{ matrix.arch }}` (D6)';
  }
  return null;
}

/// Нарушения диагностического шага упаковки MSIX в `build-desktop` (задача 2.9).
///
/// Почему: решение владельца — проверять упаковку только при ручном
/// запуске без подписи и сертификата (D20, D21). Шаг ОБЯЗАН быть:
/// только для Windows; `fvm dart run msix:create`, запущенный из
/// `apps/codelab_desktop` (`working-directory:` шага или `cd` в `run:`), с
/// `--build-windows false`, `--sign-msix false`,
/// `--output-name codelab-app-$VERSION-$TARGET` (имя D12, `TARGET` из
/// `matrix.target`; прежний литерал `…-windows-x64` допустим),
/// `--architecture "$ARCH"` (`ARCH` из `matrix.arch`, D6) и `--output-path`; `--publisher "$MSIX_PUBLISHER"`, где переменная шага из
/// `vars.MSIX_PUBLISHER` (в `run:` выражений нет, D4). Заглушка
/// `CN=CodeLab Dry Run` допустима для диагностики. Условие «есть `build-desktop`»: без
/// джоба нарушений нет (его требует `releaseJobsViolations`).
///
/// `melos exec` запрещён: он склеивает команду в строку и режет по пробелам,
/// поэтому DN вроде `CN=CodeLab Dry Run` обрезается до `CN=CodeLab`
/// (прогон 47836322530); в 2.10 подпись упала бы на несовпадении Subject.
List<String> releaseMsixDryRunViolations(File file, {required String root}) {
  final rel = p.relative(file.path, from: root);
  final jobs = WorkflowLines.read(
    file,
  ).jobs.where((j) => j.id == 'build-desktop');
  if (jobs.isEmpty) return const [];
  final job = jobs.first;
  final at0 = '$rel:1: $releaseMsixDryRunRule';
  final steps = [
    for (final s in job.steps)
      if ((s.text('run') ?? '').contains('msix:create')) s,
  ];
  if (steps.isEmpty) {
    return ['$at0: в `build-desktop` нет шага `msix:create` для Windows'];
  }
  final result = <String>[];
  for (final step in steps) {
    final run = step.text('run')!;
    final at = '$rel:${step.line}: $releaseMsixDryRunRule';
    if (!(step.text('if') ?? '').toLowerCase().contains('windows')) {
      result.add(
        '$at: шаг без условия Windows (`if: runner.os == \'Windows\'`)',
      );
    }
    if (RegExp(r'melos\s+exec').hasMatch(run)) {
      result.add(
        '$at: `melos exec` режет аргументы по пробелам (публикатор с пробелом '
        'обрезается); запускайте `fvm dart run msix:create` из '
        '`apps/codelab_desktop`',
      );
    }
    final wd = (step.text('working-directory') ?? '').trim();
    final inDesktop =
        RegExp(r'^["\x27]?\.?/?apps/codelab_desktop/?["\x27]?$').hasMatch(wd) ||
        RegExp(r'cd\s+["\x27]?\.?/?apps/codelab_desktop\b').hasMatch(run);
    if (!inDesktop) {
      result.add(
        '$at: `msix:create` не из `apps/codelab_desktop` '
        '(`working-directory:` или `cd`)',
      );
    }
    if (!RegExp(r'fvm\s+dart\s+run\s+msix:create').hasMatch(run)) {
      result.add('$at: нет `fvm dart run msix:create`');
    }
    if (!RegExp(r'--build-windows\s+false\b').hasMatch(run)) {
      result.add('$at: нет `--build-windows false`');
    }
    if (!RegExp(r'--sign-msix\s+false\b').hasMatch(run)) {
      result.add('$at: нет `--sign-msix false`');
    }
    // D6: имя — `codelab-app-$VERSION-$TARGET` с TARGET из `matrix.target`
    // либо прежний литерал `…-windows-x64`.
    final outName = RegExp(
      r'--output-name\s+["\x27]?codelab-app-\$\{?VERSION\}?-(windows-x64|\$\{?(\w+)\}?)["\x27]?(\s|$)',
    ).firstMatch(run);
    final targetVar = outName?.group(2);
    if (outName == null ||
        (targetVar != null &&
            !(step.envValue(targetVar) ?? '').contains('matrix.target'))) {
      result.add(
        '$at: нет `--output-name codelab-app-\$VERSION-\$TARGET` '
        '(`TARGET` из `matrix.target`) или `…-windows-x64`',
      );
    }
    final arch = _architectureViolation(step, run);
    if (arch != null) result.add('$at: $arch');
    if (!RegExp(r'--output-path\s+\S+').hasMatch(run)) {
      result.add('$at: нет `--output-path`');
    }
    if (!RegExp(r'--publisher\s+"\$\{?MSIX_PUBLISHER\}?"').hasMatch(run)) {
      result.add('$at: `--publisher` не из переменной `MSIX_PUBLISHER`');
    }
    if (!(step.envValue('MSIX_PUBLISHER') ?? '').contains(
      'vars.MSIX_PUBLISHER',
    )) {
      result.add('$at: `env: MSIX_PUBLISHER` не из `vars.MSIX_PUBLISHER`');
    }
    if (run.contains(r'${{')) {
      result.add('$at: выражение `\${{` в `run:` (только через `env:`, D4)');
    }
    if (!run.contains('CN=CodeLab Dry Run')) {
      result.add('$at: нет заглушки `CN=CodeLab Dry Run` для пробного прогона');
    }
  }
  return result;
}

/// Нарушения правила «Windows arm64 в сборке» для `build-desktop` и
/// `build-cli` (add-windows-arm64-release, D3, D4, D8, D11.3; сценарии
/// «Цель arm64 удалена из матрицы» и «Проверка архитектуры удалена»).
///
/// Почему: ошибка архитектуры не роняет сборку — на ARM-раннере без
/// `PROCESSOR_ARCHITECTURE=ARM64` Flutter молча берёт x64 Dart SDK и выходит
/// x64-файл (факт 2). Поэтому у обоих джобов обязаны быть: цель
/// `windows-arm64` на `windows-11-arm` с `processor-architecture: ARM64` (у
/// `build-desktop` ещё `arch: arm64`), у `windows-x64` — `AMD64` (и `x64`),
/// `PROCESSOR_ARCHITECTURE` на уровне джоба из
/// `matrix.processor-architecture` и шаг Windows с проверкой PE `Machine`
/// (`AA64` и `8664`). В шагах `build-desktop` нет литерала
/// `build/windows/x64`: путь берётся из `matrix.arch`.
///
/// Условие «есть джоб»: отсутствие `build-*` ловит [releaseJobsViolations].
/// Сообщение называет джоб и недостающее.
List<String> releaseWindowsArm64Violations(File file, {required String root}) {
  final rel = p.relative(file.path, from: root);
  final result = <String>[];
  for (final job in WorkflowLines.read(file).jobs) {
    if (job.id != 'build-desktop' && job.id != 'build-cli') continue;
    final desktop = job.id == 'build-desktop';
    final at = '$rel:${job.line}: $releaseWindowsArm64Rule: в `${job.id}`';
    final include = job.matrixInclude;
    Map<String, String>? target(String name) =>
        include.where((t) => t['target'] == name).firstOrNull;

    final arm = target('windows-arm64');
    if (arm == null) {
      result.add('$at нет цели `target: windows-arm64` в матрице');
    } else {
      if (arm['os'] != 'windows-11-arm') {
        result.add('$at у `windows-arm64` `os` не `windows-11-arm`');
      }
      if (arm['processor-architecture'] != 'ARM64') {
        result.add('$at у `windows-arm64` нет `processor-architecture: ARM64`');
      }
      if (desktop && arm['arch'] != 'arm64') {
        result.add('$at у `windows-arm64` нет `arch: arm64`');
      }
    }
    final x64 = target('windows-x64');
    if (x64 != null) {
      if (x64['processor-architecture'] != 'AMD64') {
        result.add('$at у `windows-x64` нет `processor-architecture: AMD64`');
      }
      if (desktop && x64['arch'] != 'x64') {
        result.add('$at у `windows-x64` нет `arch: x64`');
      }
    }
    if (!(job.envValue('PROCESSOR_ARCHITECTURE') ?? '').contains(
      'matrix.processor-architecture',
    )) {
      result.add(
        '$at `PROCESSOR_ARCHITECTURE` джоба не из '
        '`matrix.processor-architecture`',
      );
    }
    final machineStep = job.steps.any((s) {
      final run = s.text('run') ?? '';
      return (s.text('if') ?? '').toLowerCase().contains('windows') &&
          run.contains('AA64') &&
          run.contains('8664');
    });
    if (!machineStep) {
      result.add(
        '$at нет шага Windows с проверкой `Machine` (`AA64` и `8664`, D4)',
      );
    }
    // Шаг проверки не должен молча отключаться: `continue-on-error` делает
    // ошибку архитектуры предупреждением, а произвольное `if` пропускает
    // проверку (D4, D11.3). Для MSIX допустима только диагностика.
    final msixStep = job.steps.any(_isMsixArchStep);
    for (final s in job.steps) {
      if (!_isMachineStep(s) && !_isMsixArchStep(s)) continue;
      final sat = '$rel:${s.line}: $releaseWindowsArm64Rule: в `${job.id}`';
      final coe = (s.text('continue-on-error') ?? '').trim();
      if (coe.isNotEmpty) {
        result.add('$sat шаг проверки архитектуры с `continue-on-error: $coe`');
      }
      final cond = (s.text('if') ?? '').replaceAll(RegExp(r'\s'), '');
      if (_isMsixArchStep(s)
          ? cond != _msixCondition
          : cond.isNotEmpty &&
                !RegExp(
                  r"^(\$\{\{)?(runner\.os=='Windows'|always\(\))(\}\})?$",
                ).hasMatch(cond)) {
        result.add('$sat шаг проверки архитектуры с произвольным `if: $cond`');
      }
    }
    if (desktop && !msixStep) {
      result.add(
        '$at нет шага проверки `ProcessorArchitecture` пакета MSIX '
        'по `\$env:ARCH` (D4)',
      );
    }
    if (desktop) {
      final code = [
        for (final l in job.body)
          if (!l.trimLeft().startsWith('#')) l.split(' #').first,
      ].join('\n');
      if (code.contains('build/windows/x64')) {
        result.add(
          '$at литерал `build/windows/x64` в шагах; путь — из `matrix.arch`',
        );
      }
    }
  }
  return result;
}

/// Шаг проверки PE `Machine`: в `run:` оба ожидаемых значения.
bool _isMachineStep(WorkflowStep s) {
  final run = s.text('run') ?? '';
  return run.contains('AA64') && run.contains('8664');
}

/// Шаг проверки архитектуры пакета MSIX: `ProcessorArchitecture` и `$env:ARCH`.
bool _isMsixArchStep(WorkflowStep s) {
  final run = s.text('run') ?? '';
  return run.contains('ProcessorArchitecture') && run.contains(r'$env:ARCH');
}

/// Нарушения обращения с секретами в `sign-macos` и `sign-windows`: в `run:`
/// нет `secrets.` (секрет — через `env:` шага) и есть шаг очистки с
/// `if: always()` (сценарий «Секрет не печатается»). Отсутствующий джоб
/// пропускается: его добавляет задача 2.10.
List<String> releaseSecretHandlingViolations(
  File file, {
  required String root,
}) {
  final rel = p.relative(file.path, from: root);
  final result = <String>[];
  for (final job in WorkflowLines.read(file).jobs) {
    if (job.id != 'sign-macos' && job.id != 'sign-windows') continue;
    if (_disabledSigner(job)) continue;
    var cleanup = false;
    for (final step in job.steps) {
      if (step.text('run')?.contains('secrets.') ?? false) {
        result.add(
          '$rel:${step.line}: $releaseSecretHandlingRule: секрет в тексте `run:` джоба `${job.id}`',
        );
      }
      final cond = _condition(step.text('if'));
      if (cond == 'always()' ||
          (job.id == 'sign-macos' && cond == _macCleanup)) {
        cleanup = true;
      }
    }
    if (!cleanup) {
      result.add(
        '$rel:${job.line}: $releaseSecretHandlingRule: в `${job.id}` нет шага очистки с `if: always()`',
      );
    }
  }
  return result;
}

/// Строки блока `on:` без комментариев и отступов.
List<String> _onLines(WorkflowLines wf) {
  final at = wf.lines.indexOf('on:');
  if (at < 0) throw StateError('${wf.path}: блок on: не найден');
  final block = <String>[];
  for (var i = at + 1; i < wf.lines.length; i++) {
    final l = wf.lines[i];
    if (l.isNotEmpty && !l.startsWith(' ') && !l.startsWith('#')) break;
    block.add(l);
  }
  return _data(block);
}

/// Значение ключа джоба (отступ четыре пробела), включая вложенные строки
/// (`if: >-`, блочный `needs`); `null`, если ключа нет.
String? _jobKey(WorkflowJob job, String key) {
  final at = job.body.indexWhere(
    (l) => RegExp('^    ${RegExp.escape(key)}:').hasMatch(l),
  );
  if (at < 0) return null;
  final head = job.body[at];
  final buf = StringBuffer(
    head.substring(head.indexOf(':') + 1).split('#').first.trim(),
  );
  for (final l in job.body.skip(at + 1)) {
    if (l.trim().isEmpty) continue;
    if (l.length - l.trimLeft().length <= 4) break;
    final code = l.split('#').first.trim();
    if (code.isNotEmpty) buf.write(' $code');
  }
  return buf.toString().trim();
}

/// Идентификаторы `needs:` джоба (строка, список в скобках или блочный).
Set<String> _needs(WorkflowJob job) => {
  for (final m in RegExp(
    r'[A-Za-z0-9_][A-Za-z0-9_-]*',
  ).allMatches(_jobKey(job, 'needs') ?? ''))
    m.group(0)!,
};

/// Строки блока без комментариев и пустых, с обрезанными краями.
List<String> _data(List<String> block) => [
  for (final l in block)
    if (l.split('#').first.trim().isNotEmpty) l.split('#').first.trim(),
];

const _mode = 'needs.verify.outputs.windows_signing_mode';
const _msixCondition =
    "runner.os=='Windows'&&github.event_name=='workflow_dispatch'&&$_mode=='dry-run'";

/// До подключения Q11 только аварийной заглушке без доступа к секретам
/// не нужны окружение release и очистка временных сертификатов (D8).
bool _disabledSigner(WorkflowJob job) =>
    job.id == 'sign-windows' &&
    job.environment == null &&
    job.steps.length == 1 &&
    _failsClosed(job.steps.single) &&
    !_privileged(job);

bool _failsClosed(WorkflowStep step) =>
    step.text('if') == null &&
    step.text('continue-on-error') == null &&
    (step.text('run') ?? '').endsWith('exit 1');

bool _privileged(WorkflowJob job) =>
    job.scalar('environment') != null ||
    _data(job.body).any(
      (l) => RegExp(r'secrets\b|: *write\b|continue-on-error:').hasMatch(l),
    );

/// D8, D20. Проверяем каноническую форму условий целиком: поиск одного
/// предиката не обнаружит приписанное к нему `|| true`.
String _condition(String? value) => (value ?? '')
    .replaceFirst(RegExp(r'^[>|]-?'), '')
    .trim()
    .replaceFirst(RegExp(r'^\$\{\{'), '')
    .replaceFirst(RegExp(r'\}\}$'), '')
    .replaceAll(RegExp(r'\s'), '');

// Если checkout не состоялся, ещё нет ни скрипта очистки, ни ключей.
const _macCleanup = "always()&&steps.checkout-macos.outcome=='success'";

const _checksumsGate =
    "!cancelled()&&needs.verify.result=='success'&&"
    "needs.build-cli.result=='success'&&needs.build-desktop.result=='success'&&needs.sign-macos.result=='success'&&"
    "(($_mode=='signed'&&needs.sign-windows.result=='success'&&needs.pack-windows.result=='skipped')||"
    "(($_mode=='unsigned'||$_mode=='dry-run')&&needs.pack-windows.result=='success'&&needs.sign-windows.result=='skipped'))";

const _macMode = 'needs.verify.outputs.macos_signing_mode';
const _macTag = "($_macMode=='signed'||$_macMode=='unsigned')";
const _publishGate =
    "!cancelled()&&github.event_name=='push'&&"
    "needs.verify.result=='success'&&needs.checksums.result=='success'&&"
    "needs.attest.result=='success'&&"
    "$_macTag&&($_mode=='signed'||$_mode=='unsigned')";

// D19а, D20. Для обеих платформ режим определяется один раз общим шагом.
// Проверяем связь переменной с одноимённым выходом, чтобы не перепутать их.
bool _selectsMode(WorkflowLines wf, WorkflowJob verify, String platform) {
  final output = '${platform}_signing_mode';
  final key = output.toUpperCase();
  final selector = verify.steps
      .where((s) => s.text('id') == 'signing-modes')
      .singleOrNull;
  return selector != null &&
      selector.text('if') == null &&
      selector.text('continue-on-error') == null &&
      _data(
        verify.body,
      ).contains('$output: \${{ steps.signing-modes.outputs.$output }}') &&
      selector.envValue(key) ==
          "\${{ github.event_name == 'push' && vars.$key || '' }}" &&
      (selector.text('run') ?? '').endsWith(
        r'tool/release/signing_modes.dart >> "$GITHUB_OUTPUT"',
      ) &&
      'vars.$key'.allMatches(_data(wf.lines).join('\n')).length == 1;
}

/// D8, D19–D22. Только подписываемый тег требует доступа к ключам Apple.
/// Пробный запуск и unsigned собирают DMG без окружения release.
/// Проверяем рабочий граф и копии с подменой одного условия в каждом тесте.
List<String> releaseMacosViolations(File file, {required String root}) {
  final rel = p.relative(file.path, from: root);
  final wf = WorkflowLines.read(file);
  final jobs = {for (final job in wf.jobs) job.id: job};
  final verify = jobs['verify'];
  final publish = jobs['publish'];
  if (verify == null) return ['$rel:1: нет `verify`'];
  if (publish == null) return ['$rel:1: нет `publish`'];
  final mac = jobs['sign-macos'];
  final sums = jobs['checksums'];
  if (mac == null) return ['$rel:1: нет `sign-macos`'];
  if (sums == null) return ['$rel:1: нет `checksums`'];
  final result = <String>[];
  void issue(WorkflowJob job, String reason) {
    result.add('$rel:${job.line}: macOS D19: `${job.id}` $reason');
  }

  const push = "github.event_name=='push'";
  const apple = "$push&&$_macMode=='signed'";
  const dryRun = "github.event_name=='workflow_dispatch'&&$_macMode=='dry-run'";
  if (!_selectsMode(wf, verify, 'macos')) {
    issue(verify, 'нужен независимый выбор macos_signing_mode');
  }
  if (!_needs(mac).containsAll(['verify', 'build-cli', 'build-desktop']) ||
      mac.scalar('runs-on') != 'macos-15' ||
      _condition(mac.environment) != "$apple&&'release'||''" ||
      _condition(_jobKey(mac, 'if')) != '($push&&$_macTag)||($dryRun)' ||
      _data(mac.body).any((line) => line.startsWith('continue-on-error:'))) {
    issue(
      mac,
      'нужны обе сборки, macos-15 и окружение release только при подписи',
    );
  }

  bool artifact(WorkflowJob job, String action, String name, String path) =>
      job.steps.any(
        (s) =>
            s.uses?.target.startsWith('actions/$action-artifact@') == true &&
            s.text('if') == null &&
            s.withValue('name') == name &&
            s.withValue('path') == path,
      );
  for (final id in ['build-cli-macos-arm64', 'build-desktop-macos-universal']) {
    if (!artifact(mac, 'download', id, 'inputs/$id')) {
      issue(mac, 'нужен вход `$id`');
    }
  }
  if (!artifact(mac, 'upload', mac.id, 'dist/*')) {
    issue(mac, 'нужен артефакт sign-macos из dist');
  }

  const script = 'bash tool/release/macos.sh';
  const secrets = {
    'MACOS_CERTIFICATE_P12_BASE64',
    'MACOS_CERTIFICATE_PASSWORD',
    'APPSTORE_API_KEY_P8_BASE64',
    'APPSTORE_KEY_ID',
    'APPSTORE_ISSUER_ID',
  };
  final steps = mac.steps;
  final first = steps.firstOrNull;
  final check = first?.text('run') ?? '';
  if (first == null ||
      _condition(first.text('if')) != apple ||
      !check.contains('::error::') ||
      !check.contains('missing=1') ||
      !check.endsWith(r'exit "$missing"') ||
      !check.contains('APPLE_TEAM_ID') ||
      !secrets.every(check.contains)) {
    issue(
      mac,
      'при подписи первый шаг обязан отклонить отсутствие секретов D21',
    );
  }
  final checkout = steps.indexWhere(
    (step) =>
        step.text('id') == 'checkout-macos' &&
        step.uses?.target.startsWith('actions/checkout@') == true &&
        step.text('if') == null,
  );
  final signed = steps.indexWhere((s) => s.text('run') == '$script signed');
  final cleanup = steps.indexWhere((s) => s.text('run') == '$script cleanup');
  final smoke = steps.indexWhere(
    (s) =>
        s.text('if') == null &&
        (s.text('run') ?? '').contains(
          r'"dist/codelab-$VERSION-macos-arm64" --version',
        ) &&
        (s.text('run') ?? '').contains('tool/release/smoke_agent.dart'),
  );
  if (checkout < 1 ||
      signed <= checkout ||
      cleanup <= signed ||
      smoke <= cleanup) {
    issue(
      mac,
      'ожидается порядок checkout → подпись → очистка → дымовая проверка',
    );
  }
  for (final mode in const {
    'signed': apple,
    'unsigned': "$push&&$_macMode=='unsigned'",
    'dry-run': dryRun,
    'cleanup': _macCleanup,
  }.entries) {
    final calls = steps.where((s) => s.text('run') == '$script ${mode.key}');
    if (calls.length != 1 ||
        _condition(calls.single.text('if')) != mode.value) {
      issue(mac, 'нужен один вызов `${mode.key}` при `${mode.value}`');
    }
  }

  // Попадание даже одного дополнительного секрета в job.env или чужой шаг
  // расширяет доступ, даже если ожидаемые пять переменных тоже на месте.
  final secretRefs = RegExp(
    r'\bsecrets\b',
    caseSensitive: false,
  ).allMatches(_data(mac.body).join('\n'));
  if (secretRefs.length != 2 * secrets.length) {
    issue(mac, 'секреты допустимы только в проверке и подписи');
  }
  for (final step in steps) {
    if (step != first && step.text('run') != '$script signed') continue;
    if (_condition(step.envValue('APPLE_TEAM_ID')) != 'vars.APPLE_TEAM_ID') {
      issue(mac, 'не передан APPLE_TEAM_ID');
    }
    for (final key in secrets) {
      if (_condition(step.envValue(key)) != 'secrets.$key') {
        issue(mac, 'секрет `$key` должен поступать через env шага');
      }
    }
  }

  if (_jobKey(sums, 'continue-on-error') != null ||
      !_needs(sums).contains(mac.id) ||
      _condition(_jobKey(sums, 'if')) != _checksumsGate ||
      !artifact(sums, 'download', mac.id, 'artifacts/sign-macos')) {
    issue(sums, 'нужен успешный sign-macos и его артефакт');
  }
  // Имена должны участвовать в одном вызове stage, а не только встречаться
  // в сообщении об ошибке или в перечне для другого источника.
  final runs = sums.steps
      .where((s) => s.text('run') != null && s.text('if') == null)
      .map((s) => s.body.join('\n'));
  final staging = runs
      .expand((run) => run.replaceAll('\\\n', ' ').split('\n'))
      .map((line) => line.trim().split(RegExp(r'\s+')))
      .where(
        (words) =>
            words.length == 5 &&
            words[0] == 'stage' &&
            words[1] == 'artifacts/sign-macos',
      );
  if (!staging.any(
    (words) => words.toSet().containsAll(const [
      r'"codelab-$VERSION-macos-arm64"',
      r'"codelab-agent-$VERSION-macos-arm64"',
      r'"CodeLab-$VERSION-macos-universal.dmg"',
    ]),
  )) {
    issue(sums, 'ожидаются только DMG и два бинарника из sign-macos');
  }
  if (!_needs(publish).contains('verify') ||
      _condition(_jobKey(publish, 'if')) != _publishGate ||
      !publish.steps.any((step) {
        final run = step.text('run') ?? '';
        return _condition(step.envValue('MACOS_SIGNING_MODE')) == _macMode &&
            run.contains(r'Режим подписи macOS: $MACOS_SIGNING_MODE') &&
            run.contains(r'if [ "$MACOS_SIGNING_MODE" = "unsigned" ]; then') &&
            run.contains('Gatekeeper') &&
            run.contains('Developer ID');
      })) {
    issue(
      publish,
      'ожидаются режим macOS из verify и предупреждение Gatekeeper',
    );
  }
  return result;
}

/// Проверка режима Windows от единственного решения в verify до публикации.
///
/// Почему: ошибку подписи нельзя превращать в разрешение на выпуск без
/// подписи. Вызвать на release.yml и его временных копиях, где изменён
/// один из переходов (D8, D13, D20, add-windows-arm64-release D7).
List<String> releaseWindowsModeViolations(File file, {required String root}) {
  final rel = p.relative(file.path, from: root);
  final wf = WorkflowLines.read(file);
  final jobs = {for (final j in wf.jobs) j.id: j};
  final result = <String>[];
  void issue(String id, String reason) {
    result.add('$rel:${jobs[id]?.line ?? 1}: Windows D20: `$id` $reason');
  }

  const modeStep = 'steps.signing-modes.outputs.windows_signing_mode';
  final verify = jobs['verify'];
  if (verify == null) return ['$rel:1: нет verify для windows_signing_mode'];
  if (!_selectsMode(wf, verify, 'windows')) {
    issue('verify', 'не определяет единственный windows_signing_mode');
  }
  if (!verify.steps.any(
    (s) =>
        _condition(s.text('if')) == "$modeStep=='signed'" &&
        s.text('continue-on-error') == null &&
        (s.text('run') ?? '').endsWith('exit 1'),
  )) {
    issue('verify', 'до Q11 требуется отказ при signed');
  }

  const signed = "github.event_name=='push'&&$_mode=='signed'";
  const packed =
      "(github.event_name=='push'&&$_mode=='unsigned')||"
      "(github.event_name=='workflow_dispatch'&&$_mode=='dry-run')";
  for (final id in ['pack-windows', 'sign-windows']) {
    final job = jobs[id];
    final sign = id == 'sign-windows';
    if (job == null ||
        job.runsOn != 'windows-2022' ||
        !_needs(job).containsAll(['verify', 'build-cli', 'build-desktop']) ||
        _condition(_jobKey(job, 'if')) != (sign ? signed : packed) ||
        (sign ? !_disabledSigner(job) : _privileged(job))) {
      issue(
        id,
        'нужен изолированный джоб с условием выбора режима и без прав записи',
      );
    }
  }

  final pack = jobs['pack-windows'];
  if (pack != null) {
    for (final arch in ['x64', 'arm64']) {
      for (final kind in ['desktop', 'cli']) {
        final input = 'build-$kind-windows-$arch';
        if (!pack.steps.any(
          (s) =>
              s.withValue('name') == input &&
              s.withValue('path') == 'inputs/$input',
        )) {
          issue('pack-windows', 'нет входа $input');
        }
      }
    }
    if (!pack.steps.any(
      (s) =>
          s.withValue('name') == 'pack-windows' &&
          s.withValue('path') == 'dist/*.zip' &&
          s.withValue('if-no-files-found') == 'error',
    )) {
      issue('pack-windows', 'нужна отдельная загрузка ZIP');
    }
  }
  final desktop = jobs['build-desktop'];
  if (desktop != null) {
    final steps = desktop.steps;
    final raw = steps
        .where(
          (s) => s.withValue('path')?.endsWith('/runner/Release/') ?? false,
        )
        .firstOrNull;
    final create = steps
        .where((s) => (s.text('run') ?? '').contains('msix:create'))
        .firstOrNull;
    if (raw == null || create == null || raw.line >= create.line) {
      issue(
        'build-desktop',
        'загрузка Release должна предшествовать упаковке MSIX',
      );
    }
    final msix = steps.where(
      (s) =>
          s == create ||
          _isMsixArchStep(s) ||
          (s.withValue('name') ?? '').endsWith('-msix'),
    );
    if (msix.length != 3 ||
        msix.any(
          (s) =>
              _condition(s.text('if')) != _msixCondition ||
              s.text('continue-on-error') != null,
        )) {
      issue('build-desktop', 'все три шага MSIX обязательны только в dry-run');
    }
  }

  final sums = jobs['checksums'];
  if (sums != null) {
    final gate = _condition(_jobKey(sums, 'if'));
    if (!_needs(sums).containsAll(['verify', 'pack-windows', 'sign-windows']) ||
        gate != _checksumsGate) {
      issue(
        'checksums',
        'ожидаются success выбранной ветки, skipped другой и успех всех сборок',
      );
    }
    for (final id in ['pack-windows', 'sign-windows']) {
      if (!sums.steps.any(
        (s) =>
            s.withValue('name') == id &&
            s.withValue('path') == 'artifacts/$id' &&
            _condition(s.text('if')) == "needs.$id.result=='success'",
      )) {
        issue('checksums', 'нет загрузки артефакта $id');
      }
    }
  }
  const modeEnv = r'${{ needs.verify.outputs.windows_signing_mode }}';
  if (sums != null &&
      !sums.steps.any((s) {
        final run = s.text('run') ?? '';
        return s.envValue('WINDOWS_SIGNING_MODE') == modeEnv &&
            run.contains('push:signed) windows=artifacts/sign-windows') &&
            run.contains(
              'push:unsigned|workflow_dispatch:dry-run) windows=artifacts/pack-windows',
            );
      })) {
    issue('checksums', 'источник ZIP должен соответствовать режиму');
  }
  final publish = jobs['publish'];
  if (publish != null &&
      (!_needs(publish).contains('verify') ||
          _condition(_jobKey(publish, 'if')) != _publishGate ||
          !publish.steps.any((s) {
            final run = s.text('run') ?? '';
            return s.envValue('WINDOWS_SIGNING_MODE') == modeEnv &&
                run.contains('SmartScreen') &&
                run.contains('windows-x64') &&
                run.contains('windows-arm64') &&
                run.contains('Windows 11') &&
                run.contains('unsigned') &&
                !run.toLowerCase().contains('msix');
          }))) {
    issue(
      'publish',
      'нужны успех checksums, режим из verify и предупреждение SmartScreen',
    );
  }
  return result;
}
