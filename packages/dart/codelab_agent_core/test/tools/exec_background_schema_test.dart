import 'dart:convert';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/tools/builtin/exec.dart';
import 'package:codelab_agent_core/src/tools/builtin/job_kill.dart';
import 'package:codelab_agent_core/src/tools/builtin/job_output.dart';
import 'package:test/test.dart';

/// Схемы `exec` и `job_*` (agent-tools «Фоновые команды: exec с
/// run_in_background», сценарий «Схема без фонового режима»; design.md change
/// `add-background-jobs`, D2, D6, D12; `17-9-background-commands.md`
/// §17.9.2.3; задача 1.11).
///
/// Уровень инструмента: наличие параметра задаёт флаг `backgroundEnabled`.
/// Половины сценария про сессию (`jobs.enabled: false`, дочерняя сессия без
/// `job_*` в схемах шага) проверяют задачи 1.17 и 1.19, где появляется решение
/// сессии о фоновом режиме.
void main() {
  // Замороженная копия схемы `exec` до change: сравнение с самой собой
  // ничего не доказывает.
  const legacySchema =
      '{"type":"object","properties":{'
      '"command":{"type":"string","description":"Shell command to run."},'
      '"timeout":{"type":"integer","description":"Timeout in seconds. '
      'Default 120, maximum 3600."},'
      '"cwd":{"type":"string","description":"Working directory, relative '
      'to the workspace root. Default: root."}},'
      '"required":["command"]}';

  Map<String, Object?> properties(AgentTool tool) =>
      (tool.parameters['properties']! as Map).cast<String, Object?>();

  test('scenario "Схема без фонового режима": exec is byte-equal to the '
      'schema before the change', () {
    expect(jsonEncode(ExecTool().parameters), legacySchema);
    expect(properties(ExecTool()), isNot(contains('run_in_background')));
  });

  test('with the background mode exec gets run_in_background and the '
      'timeout text with jobs.max_duration', () {
    final tool = ExecTool(
      backgroundEnabled: true,
      backgroundMaxDuration: const Duration(hours: 8),
    );

    final props = properties(tool);

    expect(props['run_in_background'], isA<Map<String, Object?>>());
    final flag = props['run_in_background']! as Map<String, Object?>;
    expect(flag['type'], 'boolean');
    expect(flag['default'], false);
    expect(flag['description'], contains('job_output'));
    expect(flag['description'], contains('job_kill'));
    expect(
      (props['timeout']! as Map)['description'],
      'Timeout in seconds. Default 120, maximum 3600. For a background '
      'command the default and the maximum are 28800.',
    );
    // Остальные параметры и required не меняются.
    final legacy = jsonDecode(legacySchema) as Map<String, Object?>;
    final legacyProps = legacy['properties']! as Map<String, Object?>;
    expect(props['command'], legacyProps['command']);
    expect(props['cwd'], legacyProps['cwd']);
    expect(tool.parameters['required'], ['command']);
    expect(props.keys, isNot(contains('detach')));
  });

  test('the default jobs.max_duration of the tool is 8 hours', () {
    final description =
        (properties(ExecTool(backgroundEnabled: true))['timeout']!
                as Map)['description']
            as String;

    expect(description, endsWith('are 28800.'));
  });

  test('job_output: schema, tier read, kind read, parallel (D6)', () {
    final tool = JobOutputTool();

    expect(tool.name, 'job_output');
    expect(tool.tier, ToolTier.read);
    expect(tool.kind, ToolKind.read);
    expect(tool.executionMode, ToolExecutionMode.parallel);
    expect(tool.parameters['required'], anyOf(isNull, isEmpty));
    final props = properties(tool);
    expect(props.keys.toSet(), {'id', 'offset', 'tail', 'wait_seconds'});
    expect((props['id']! as Map)['type'], 'string');
    expect((props['offset']! as Map)['type'], 'integer');
    expect((props['offset']! as Map)['minimum'], 0);
    expect((props['tail']! as Map)['type'], 'integer');
    expect((props['tail']! as Map)['minimum'], 1);
    expect((props['tail']! as Map)['maximum'], 2000);
    expect((props['wait_seconds']! as Map)['type'], 'integer');
    expect((props['wait_seconds']! as Map)['minimum'], 0);
    expect((props['wait_seconds']! as Map)['maximum'], 120);
    expect((props['wait_seconds']! as Map)['default'], 0);
  });

  test('job_kill: id is required, tier read, kind other, sequential', () {
    final tool = JobKillTool();

    expect(tool.name, 'job_kill');
    expect(tool.tier, ToolTier.read);
    expect(tool.kind, ToolKind.other, reason: 'D1: not "think"');
    expect(tool.executionMode, ToolExecutionMode.sequential);
    expect(properties(tool).keys.toSet(), {'id'});
    expect((properties(tool)['id']! as Map)['type'], 'string');
    expect(tool.parameters['required'], ['id']);
  });
}
