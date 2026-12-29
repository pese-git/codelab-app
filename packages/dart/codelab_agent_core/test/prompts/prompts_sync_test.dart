import 'dart:io';

import 'package:test/test.dart';

import '../../tool/gen_prompts.dart';
import '../support/package_dir.dart';

void main() {
  // PR-1: сгенерированный файл соответствует исходникам. Обновить его —
  // `fvm dart run tool/gen_prompts.dart` в каталоге пакета.
  test('prompts.g.dart matches prompts/**/*.md', () {
    final files = readPromptFiles(Directory(corePath('prompts')));
    final generated = generatePrompts(files);

    expect(
      generated,
      File(corePath('lib/src/prompts/prompts.g.dart')).readAsStringSync(),
    );
  });

  test('every stage 2 prompt file exists', () {
    final files = readPromptFiles(Directory(corePath('prompts'))).keys;

    expect(
      files,
      containsAll([
        'system/base.md',
        'system/untrusted.md',
        'modes/plan.md',
        'tools/read.md',
        'tools/edit.md',
        'tools/listing.md',
        'tools/exec.md',
        'tools/tasks.md',
        for (final tool in [
          'read',
          'write',
          'edit',
          'ls',
          'search',
          'exec',
          'task_create',
          'task_update',
          'task_list',
          'task_get',
        ])
          'tool_descriptions/$tool.md',
      ]),
    );
    // D13: update_plan и его секция удалены.
    expect(files, isNot(contains('tools/plan.md')));
    expect(files, isNot(contains('tool_descriptions/update_plan.md')));
  });

  // agent-prompts «Промпты фоновых команд и таймаута»; design.md change
  // `add-background-jobs`, D10: тексты о таймауте лежат в исходниках (а значит,
  // после `gen_prompts` и в `prompts.g.dart`). Секция `tools/exec_background`
  // и описания `job_*` проверяются задачами 1.x после появления инструментов.
  test('exec prompts say that a timeout is a failure (D10)', () {
    final files = readPromptFiles(Directory(corePath('prompts')));

    expect(
      files['tools/exec.md'],
      contains(
        'A timeout\n  is a failure, not a sign that the command is running',
      ),
    );
    expect(
      files['tool_descriptions/exec.md'],
      contains('stopped'),
      reason: 'описание exec упоминает остановку по таймауту',
    );
  });
}
