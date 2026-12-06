// Правила гигиены workflow CI как функции над `WorkflowLines`.
//
// Почему отдельный файл: тесты сторожа (`workflow_hygiene_test.dart`) и
// следующие правила change `harden-ci-and-add-release-pipeline` берут одни и
// те же перечень файлов и сообщения о нарушениях; дублировать их нельзя.
//
// Для чего: каждая функция возвращает строки `путь:номер: правило: …` —
// пустой список означает «правило выполнено» (`testing-quality`, требование
// «Гигиена workflow CI»; `docs/architecture/testing.md` §74).
//
// Как использовать: `workflowFiles(root)` даёт файлы, затем нужная проверка.
import 'dart:io';

import 'package:path/path.dart' as p;

import 'workflow_lines.dart';

/// Название правила закрепления по SHA в сообщениях (D2).
const pinRule = 'закрепление action по SHA (D2)';

/// Название правила прав токена в сообщениях (D4).
const permissionsRule = 'минимальные права токена (D4)';

/// Название правила лимита времени джоба в сообщениях (D4).
const timeoutRule = 'timeout-minutes у джоба (D4)';

/// Название правила токена checkout в сообщениях (D4).
const persistRule = 'persist-credentials: false у checkout (D4)';

/// Название правила версии FVM в сообщениях (D3).
const fvmRule = 'версия FVM — одна переменная (D3)';

/// Название правила архитектуры в ключе кэша в сообщениях (D6).
const cacheArchRule = 'runner.arch в ключе кэша (D6)';

/// Название правила concurrency приёмки в сообщениях (D5).
const concurrencyRule = 'concurrency приёмки как в ci.yml (D5)';

/// Название правила общих шагов приёмки в сообщениях (D7).
const e2ePrepareRule = 'общие шаги приёмки в prepare (D7)';

/// Имя единственной переменной версии FVM в `prepare` (D3).
const fvmVersionVar = 'FVM_VERSION';

/// Джобы с правом записи по файлам: единственное исключение D4 — `release.yml`
/// (требование `release-pipeline` «Workflow выпуска»). Для них разрешён любой
/// `write`; подписывающий джоб — в [idTokenOnlyJobs].
const writeAllowedJobs = <String, Set<String>>{
  'release.yml': {'publish', 'attest', 'site-deploy'},
};

/// Джобы, которым разрешено только право `id-token: write` (OIDC-токен для
/// облачной подписи), без `contents`, `attestations` и прочих `write`: D4,
/// дельта `release-pipeline`. Подписывающий джоб не публикует и не
/// аттестует, поэтому широкие права ему не нужны.
const idTokenOnlyJobs = <String, Set<String>>{
  'release.yml': {'sign-windows'},
};

/// Название правила «без выражений в run» в сообщениях (D4, безопасность).
const runExpressionRule = 'нет `\${{` внутри run (D4)';

/// Полный SHA коммита: ровно 40 шестнадцатеричных символов.
final _sha = RegExp(r'^[0-9a-f]{40}$');

/// Комментарий с тегом версии `vX.Y.Z`: три числа, допускается суффикс
/// предварительной версии (`-rc.1`).
final _versionComment = RegExp(r'^v\d+\.\d+\.\d+([-+]\S*)?(\s|$)');

/// Файлы, к которым применяются правила: `.github/workflows/*.yml` и
/// composite actions `.github/actions/**/action.yml` (и `action.yaml`) под
/// [root].
List<File> workflowFiles(String root) {
  final github = Directory(p.join(root, '.github'));
  if (!github.existsSync()) return const [];
  final files = <File>[];
  final workflows = Directory(p.join(github.path, 'workflows'));
  if (workflows.existsSync()) {
    files.addAll(
      workflows.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.yml') || f.path.endsWith('.yaml'),
      ),
    );
  }
  final actions = Directory(p.join(github.path, 'actions'));
  if (actions.existsSync()) {
    files.addAll(
      actions
          .listSync(recursive: true)
          .whereType<File>()
          .where(
            (f) => const {
              'action.yml',
              'action.yaml',
            }.contains(p.basename(f.path)),
          ),
    );
  }
  files.sort((a, b) => a.path.compareTo(b.path));
  return files;
}

/// Нарушения закрепления по SHA в [files]: строки `путь:номер: правило: …`.
///
/// Внешний `uses:` обязан иметь `@<40 hex>` и комментарий `# vX.Y.Z` в той же
/// строке; локальный `./…` исключён.
List<String> pinViolations(Iterable<File> files, {required String root}) {
  final result = <String>[];
  for (final file in files) {
    final rel = p.relative(file.path, from: root);
    for (final u in WorkflowLines.read(file).uses) {
      if (u.isLocal) continue;
      final where = '$rel:${u.line}: $pinRule';
      final ref = u.ref;
      if (ref == null || !_sha.hasMatch(ref)) {
        result.add('$where: `${u.target}` — нужен полный SHA из 40 hex');
      } else if (u.comment == null || !_versionComment.hasMatch(u.comment!)) {
        result.add('$where: `${u.target}` — нужен комментарий `# vX.Y.Z`');
      }
    }
  }
  return result;
}

/// Нарушения прав токена в workflow из [files] (composite actions без джобов
/// пропускаются).
///
/// Требует `contents: read` в `permissions:` верхнего уровня и запрещает
/// право `write` (и `write-all`) на верхнем уровне и в джобах, кроме
/// [allowed] (по умолчанию [writeAllowedJobs]: джобы `release.yml`) и
/// [idTokenOnly] (по умолчанию [idTokenOnlyJobs]: только `id-token: write`).
List<String> permissionsViolations(
  Iterable<File> files, {
  required String root,
  Map<String, Set<String>> allowed = writeAllowedJobs,
  Map<String, Set<String>> idTokenOnly = idTokenOnlyJobs,
}) {
  final result = <String>[];
  final writes = RegExp(r'(:\s*write\b|write-all)');
  for (final file in files) {
    if (!_isWorkflow(file)) continue;
    final rel = p.relative(file.path, from: root);
    final wf = WorkflowLines.read(file);
    final top = _data(wf.topLevelBlock('permissions'));
    final topLine = wf.topLevelLine('permissions') ?? 1;
    if (!top.any((l) => RegExp(r'^contents:\s*read$').hasMatch(l))) {
      result.add(
        '$rel:$topLine: $permissionsRule: нет `contents: read` в '
        '`permissions:` верхнего уровня',
      );
    }
    if (top.any(writes.hasMatch)) {
      result.add(
        '$rel:$topLine: $permissionsRule: право записи на верхнем уровне',
      );
    }
    final okJobs = allowed[p.basename(file.path)] ?? const <String>{};
    final idJobs = idTokenOnly[p.basename(file.path)] ?? const <String>{};
    for (final job in wf.jobs) {
      if (okJobs.contains(job.id)) continue;
      final perms = _data(job.permissions);
      final hasForbidden = idJobs.contains(job.id)
          ? perms.any(
              (l) =>
                  writes.hasMatch(l) &&
                  !RegExp(r'^id-token:\s*write$').hasMatch(l),
            )
          : perms.any(writes.hasMatch);
      if (hasForbidden) {
        result.add(
          '$rel:${job.line}: $permissionsRule: право записи в джобе '
          '`${job.id}`',
        );
      }
    }
  }
  return result;
}

/// Нарушения лимита времени: джоб workflow из [files] без `timeout-minutes`.
List<String> timeoutViolations(Iterable<File> files, {required String root}) {
  final result = <String>[];
  for (final file in files) {
    if (!_isWorkflow(file)) continue;
    final rel = p.relative(file.path, from: root);
    for (final job in WorkflowLines.read(file).jobs) {
      if (!job.hasTimeout) {
        result.add(
          '$rel:${job.line}: $timeoutRule: у джоба `${job.id}` нет '
          '`timeout-minutes`',
        );
      }
    }
  }
  return result;
}

/// Нарушения токена checkout: шаг `actions/checkout` без
/// `persist-credentials: false` (в workflow и в composite actions).
List<String> persistCredentialsViolations(
  Iterable<File> files, {
  required String root,
}) {
  final result = <String>[];
  for (final file in files) {
    final rel = p.relative(file.path, from: root);
    for (final step in WorkflowLines.read(file).steps) {
      final u = step.uses;
      if (u == null || !u.target.startsWith('actions/checkout@')) continue;
      if (step.withValue('persist-credentials') != 'false') {
        result.add(
          '$rel:${step.line}: $persistRule: checkout без '
          '`persist-credentials: false`',
        );
      }
    }
  }
  return result;
}

/// Нарушения версии FVM: `dart pub global activate fvm` без версии, заданной
/// переменной `FVM_VERSION`.
///
/// Форма (D3): у шага с активацией есть `env:` с непустым `FVM_VERSION`, а
/// команда читает её — `activate fvm "$FVM_VERSION"` (допустимы `$FVM_VERSION`
/// и `${FVM_VERSION}`). Литерал версии в команде — нарушение: версия должна
/// жить в одном месте.
List<String> fvmVersionViolations(
  Iterable<File> files, {
  required String root,
}) {
  final result = <String>[];
  final activate = RegExp(r'pub\s+global\s+activate\s+fvm\b(.*)$');
  final reads = RegExp(
    r'^["\x27]?\$(\{' +
        fvmVersionVar +
        r'\}|' +
        fvmVersionVar +
        r')["\x27]?(\s|$)',
  );
  for (final file in files) {
    final rel = p.relative(file.path, from: root);
    for (final step in WorkflowLines.read(file).steps) {
      for (var i = 0; i < step.body.length; i++) {
        final m = activate.firstMatch(step.body[i].split('#').first);
        if (m == null) continue;
        final at = '$rel:${step.line + i}: $fvmRule';
        if (!reads.hasMatch(m.group(1)!.trim())) {
          result.add('$at: активация без версии `\$$fvmVersionVar`');
        } else if ((step.envValue(fvmVersionVar) ?? '').isEmpty) {
          result.add('$at: у шага нет `env: $fvmVersionVar` с версией');
        }
      }
    }
  }
  return result;
}

/// Нарушения ключа кэша: у шага `actions/cache` в `key:` или `restore-keys:`
/// нет `runner.arch` (цели `linux-arm64` и `macos-arm64`, D6).
///
/// Значение ключа читается и в блочной форме (`|`, `>-`): учитываются все
/// строки с отступом глубже ключа.
List<String> cacheArchViolations(Iterable<File> files, {required String root}) {
  final result = <String>[];
  for (final file in files) {
    final rel = p.relative(file.path, from: root);
    for (final step in WorkflowLines.read(file).steps) {
      final u = step.uses;
      if (u == null || !u.target.startsWith('actions/cache@')) continue;
      for (final key in const ['key', 'restore-keys']) {
        final text = step.withValue(key);
        if (text == null) {
          if (key == 'key') {
            result.add('$rel:${step.line}: $cacheArchRule: нет `key:`');
          }
        } else if (!text.contains('runner.arch')) {
          result.add(
            '$rel:${step.line}: $cacheArchRule: в `$key:` нет `runner.arch`',
          );
        }
      }
    }
  }
  return result;
}

/// Нарушения concurrency: группа должна содержать `github.run_id` для
/// `workflow_dispatch` (ручные запуски не вытесняют друг друга).
///
/// Проверяются все workflow из [files] с `workflow_dispatch` в `on:` и все
/// `app-e2e-*.yml`. У приёмки дополнительно `cancel-in-progress` истинно
/// только для `pull_request` (литерал `true` или выражение без
/// `pull_request` — нарушение): прогон на устройстве дорог и вытесняется
/// только новым коммитом того же pull request (D5).
List<String> concurrencyViolations(
  Iterable<File> files, {
  required String root,
}) {
  final result = <String>[];
  for (final file in files) {
    if (!_isWorkflow(file)) continue;
    final name = p.basename(file.path);
    final isE2e = name.startsWith('app-e2e-') && name.endsWith('.yml');
    final wf = WorkflowLines.read(file);
    if (!isE2e && !wf.events.contains('workflow_dispatch')) continue;
    final rel = p.relative(file.path, from: root);
    final at = wf.topLevelLine('concurrency') ?? 1;
    final group = wf.topLevelValue('concurrency', 'group');
    if (group == null ||
        !group.contains('github.run_id') ||
        !group.contains('workflow_dispatch')) {
      result.add(
        '$rel:$at: $concurrencyRule: группа без `github.run_id` для '
        '`workflow_dispatch`',
      );
    }
    if (!isE2e) continue;
    final cancel = wf.topLevelValue('concurrency', 'cancel-in-progress');
    if (cancel == null ||
        cancel == 'true' ||
        !cancel.contains('pull_request')) {
      result.add(
        '$rel:$at: $concurrencyRule: `cancel-in-progress` должен быть '
        'истинным только для `pull_request`',
      );
    }
  }
  return result;
}

/// Нарушения: выражение `${{ … }}` внутри `run:` шага.
///
/// Почему: выражение подставляется в текст скрипта до запуска shell, поэтому
/// недоверенное значение (имя ветки, заголовок PR, вход матрицы) становится
/// кодом. Значение передаётся через `env:` шага и читается как переменная
/// shell (D4). `#`-комментарии внутри `run:` не считаются.
List<String> runExpressionViolations(
  Iterable<File> files, {
  required String root,
}) {
  final result = <String>[];
  for (final file in files) {
    final rel = p.relative(file.path, from: root);
    for (final step in WorkflowLines.read(file).steps) {
      final run = step.text('run');
      if (run == null || !run.contains('\${{')) continue;
      result.add(
        '$rel:${step.line}: $runExpressionRule: значение передаётся через '
        '`env:` шага',
      );
    }
  }
  return result;
}

/// Нарушения D7: каждый `app-e2e-*.yml` из [files] вызывает
/// `./.github/actions/prepare` с `with: link-sdk: 'true'` и не содержит своих
/// шагов `fvm use` и `flutter doctor` (они живут в `prepare` один раз).
/// Комментарии не считаются: проверяются только строки `run:` и тела шагов
/// без `#`-хвоста.
List<String> e2ePrepareViolations(
  Iterable<File> files, {
  required String root,
}) {
  final result = <String>[];
  for (final file in files) {
    final name = p.basename(file.path);
    if (!_isWorkflow(file) ||
        !name.startsWith('app-e2e-') ||
        !name.endsWith('.yml')) {
      continue;
    }
    final rel = p.relative(file.path, from: root);
    final lines = WorkflowLines.read(file);
    final prepares = [
      for (final s in lines.steps)
        if (s.uses?.target == './.github/actions/prepare') s,
    ];
    if (prepares.isEmpty) {
      result.add(
        '$rel:1: $e2ePrepareRule: нет шага `./.github/actions/prepare`',
      );
    }
    for (final s in prepares) {
      final v = s.withValue('link-sdk')?.replaceAll(RegExp('[\'"]'), '');
      if (v != 'true') {
        result.add(
          "$rel:${s.line}: $e2ePrepareRule: у prepare нет `link-sdk: 'true'`",
        );
      }
    }
    for (final s in lines.steps) {
      for (final (i, l) in s.body.indexed) {
        final code = l.split('#').first;
        for (final bad in const ['fvm use', 'flutter doctor']) {
          if (code.contains(bad)) {
            result.add(
              '$rel:${s.line + i}: $e2ePrepareRule: свой шаг `$bad` '
              '(должен быть в prepare)',
            );
          }
        }
      }
    }
  }
  return result;
}

bool _isWorkflow(File f) => p.basename(p.dirname(f.path)) == 'workflows';

/// Строки данных блока: без комментариев и пустых, с обрезанными краями.
List<String> _data(List<String> block) => [
  for (final l in block)
    if (l.split('#').first.trim().isNotEmpty) l.split('#').first.trim(),
];
