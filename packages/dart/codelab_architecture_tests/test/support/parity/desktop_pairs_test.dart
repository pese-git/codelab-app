// Парная проверка Desktop (clarify-desktop-parity-coverage, D3–D4).
// В каждом отчёте есть и успешный сосед. Он не должен скрывать потерю
// сценария ни по прямой ссылке на файл, ни при свёртке app:*.
import 'package:test/test.dart';

import 'allowed_skips.dart';
import 'matrix_parser.dart';
import 'parity_test_kit.dart';
import 'verdict.dart';

const _files = {
  'agents_modes_settings': ['home-modes'],
  'connection_profiles': ['ws-env', 'ws-store'],
  'embedded_provider_settings': ['home-provider', 'ws-readonly'],
  'mcp_settings': ['home-mcp-add', 'home-mcp-disable', 'stdio-mcp'],
  'onboarding': ['home-onboarding'],
  'session_list_load': ['ws-reconnect'],
  'skills_settings': ['home-skills', 'home-skill-disable'],
};
const _reasons = {
  'ws-env': 'ws-process',
  'ws-store': 'ws-process',
  'ws-readonly': 'ws-process',
  'ws-reconnect': 'ws-process',
  'stdio-mcp': 'stdio-process',
};
const _legacy = 'the embedded agent starts no stdio child process';
const _modes = ['dart-agent', 'embedded'];

T _record(String id, String mode) {
  final reason = mode == 'embedded' ? _reasons[id] : null;
  final name = '[desktop:$id] scenario';
  return reason == null ? T(name) : T('$name [skipped: $reason]', skip: '');
}

void main() {
  late Tree repo;
  late Tree reports;
  setUp(() {
    repo = Tree('pairs_repo_');
    reports = Tree('pairs_reports_');
    addTearDown(repo.dispose);
    addTearDown(reports.dispose);
  });

  // Подменяем только один результат. Остальные пары того же файла корректны.
  List<EvidenceVerdict> evaluate({
    String file = 'session_list_load',
    String mode = 'embedded',
    String? replace,
    List<T> withTests = const [],
    bool nightly = false,
    bool omit = false,
    bool truncate = false,
    bool failed = false,
  }) {
    final filename = '${file}_flow_test.dart';
    repo.put('apps/codelab_desktop/integration_test/$filename');
    for (final source in _modes) {
      final target = mode == source;
      if (target && omit) continue;
      final json = jsonReport([
        const T('successful neighbour'),
        for (final id in _files[file] ?? const <String>[])
          if (!target || id != replace) _record(id, source),
        if (target) ...withTests,
      ], success: !(target && failed));
      reports.put(
        'app/$source/$filename.json',
        target && truncate
            ? json.substring(0, json.lastIndexOf('{"type":"done"'))
            : json,
      );
    }
    return computeVerdicts(
      rows: [
        MatrixRow(id: 'D-03', line: 1, criterion: '`app:$filename`'),
        const MatrixRow(id: 'D-04', line: 2, criterion: '`app:*`'),
      ],
      repoRoot: repo.path,
      resultsDir: reports.path,
      appResultsDir: nightly ? null : reports.path,
      allowedSkips: allowedSkips,
    );
  }

  void check(List<EvidenceVerdict> verdicts, Object status) {
    expect(verdicts.map((v) => v.rowId), ['D-03', 'D-04']);
    expect(
      verdicts.map((v) => v.status),
      everyElement(status),
      reason: verdicts.map((v) => v.toLine()).join('\n'),
    );
  }

  final rejected = isNot(anyOf(EvidenceStatus.pass, EvidenceStatus.deferred));
  for (final MapEntry(key: file, value: ids) in _files.entries) {
    group(file, () {
      test('все обязательные результаты есть', () {
        check(evaluate(file: file), EvidenceStatus.pass);
      });
      for (final id in ids) {
        for (final mode in _modes) {
          test('$mode потерял $id', () {
            final verdicts = evaluate(file: file, mode: mode, replace: id);
            check(verdicts, rejected);
            for (final verdict in verdicts) {
              expect(
                verdict.toLine(),
                allOf(contains(file), contains(mode), contains(id)),
              );
            }
          });
          test('$mode дублирует $id', () {
            check(
              evaluate(file: file, mode: mode, withTests: [_record(id, mode)]),
              rejected,
            );
          });
          test('$mode падение $id', () {
            check(
              evaluate(
                file: file,
                mode: mode,
                replace: id,
                failed: true,
                withTests: [T('[desktop:$id] test', result: 'failure')],
              ),
              EvidenceStatus.failed,
            );
          });
        }
        final reason = _reasons[id];
        if (reason == null) {
          test('$id требует реального запуска', () {
            check(
              evaluate(
                file: file,
                replace: id,
                withTests: [
                  T('[desktop:$id] test [skipped: home-config]', skip: ''),
                ],
              ),
              rejected,
            );
          });
        } else {
          test('$id требует успеха в dart-agent', () {
            check(
              evaluate(
                file: file,
                mode: 'dart-agent',
                replace: id,
                withTests: [_record(id, 'embedded')],
              ),
              rejected,
            );
          });
          test('$id принимает совпадающую причину из metadata', () {
            check(
              evaluate(
                file: file,
                replace: id,
                withTests: [
                  T('[desktop:$id] test [skipped: $reason]', skip: reason),
                ],
              ),
              EvidenceStatus.pass,
            );
          });
        }
      }
    });
  }

  const name = '[desktop:ws-reconnect] test';
  const note = '[skipped: ws-process]';
  for (final MapEntry(key: description, value: record) in const {
    'нет префикса': T('test $note', skip: ''),
    'нет пробела после id': T('[desktop:ws-reconnect]test $note', skip: ''),
    'префикс в середине': T('group $name $note', skip: ''),
    'два id': T('$name [desktop:ws-env] $note', skip: ''),
    'чужой файл': T('[desktop:ws-env] test $note', skip: ''),
    'два суффикса': T('$name $note $note', skip: ''),
    'нет суффикса': T(name, skip: 'ws-process'),
    'суффикс не в конце': T('$name $note more', skip: ''),
    'дописанная причина': T('$name [skipped: ws-process more]', skip: ''),
    'другой транспорт': T('$name [skipped: stdio-process]', skip: ''),
    'противоречие metadata': T('$name $note', skip: 'other'),
    'успех с пометкой': T('$name $note'),
    'успех вместо обязательного пропуска': T(name),
    'старый общий шаблон': T('$name [skipped: $_legacy]', skip: ''),
  }.entries) {
    test(description, () {
      check(evaluate(replace: 'ws-reconnect', withTests: [record]), rejected);
    });
  }

  test('чужой id рядом с корректным результатом', () {
    check(
      evaluate(withTests: const [T('[desktop:home-modes] test')]),
      rejected,
    );
  });
  test('причина транспорта не действует у home-проверки', () {
    check(
      evaluate(
        file: 'embedded_provider_settings',
        replace: 'home-provider',
        withTests: const [T('[desktop:home-provider] test $note', skip: '')],
      ),
      rejected,
    );
  });
  test('транспортная причина не разрешена в постороннем файле', () {
    check(
      evaluate(
        file: 'chat',
        withTests: const [T('$name $note', skip: '')],
      ),
      rejected,
    );
  });
  for (final mode in _modes) {
    test(
      '$mode отсутствует',
      () => check(evaluate(mode: mode, omit: true), rejected),
    );
    test(
      '$mode оборван',
      () => check(evaluate(mode: mode, truncate: true), EvidenceStatus.failed),
    );
    test(
      '$mode завершён с ошибкой без упавшего теста',
      () => check(evaluate(mode: mode, failed: true), EvidenceStatus.failed),
    );
  }
  test('без отчётов app остаётся deferred', () {
    check(evaluate(nightly: true), EvidenceStatus.deferred);
  });
  test('сохраняется прежнее правило для запуска stdio', () {
    check(
      evaluate(
        file: 'stdio_connect',
        withTests: const [T('stdio [skipped: $_legacy]', skip: '')],
      ),
      EvidenceStatus.pass,
    );
  });
}
