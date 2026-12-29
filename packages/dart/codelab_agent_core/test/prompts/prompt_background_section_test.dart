import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/prompts/compose.dart';
import 'package:test/test.dart';

import '../subagents/subagent_rig.dart'
    show SubagentRig, LayeredConfigSource, replyStep, windowedValues;
import '../config/config_support.dart' show baseValues, withValues;
import '../permissions/fake_gate.dart';
import '../support/package_dir.dart';
import '../support/spawning_env.dart';
import 'compose_test.dart' show allTools, inputs;

/// Секция фона в системном промпте (agent-prompts «Секция фона только с
/// инструментами»; design.md change `add-background-jobs`, D2, D12; задача
/// 1.21). Секция `tools/exec_background` входит сразу после `tools/exec`,
/// только если среди инструментов сессии есть `job_output` и `job_kill` (PR-6):
/// без них промпт называл бы модели несуществующие инструменты.
///
/// Красные до задачи 1.22: файла `tools/exec_background.md` и секции нет;
/// golden `embedded-cli-standard-jobs.txt` создаёт реализация вместе с текстом
/// (`UPDATE_GOLDEN=1 fvm dart test test/prompts/prompt_background_section_test.dart`),
/// а не тест: тексты секции пишутся заново в 1.22 (`AGENTS.md` §5).
void main() {
  final update = Platform.environment['UPDATE_GOLDEN'] == '1';
  const jobTools = {'job_output', 'job_kill'};

  String golden(String name) =>
      File(corePath('test/prompts/golden/$name.txt')).readAsStringSync();

  test('без job_* инструментов промпт embedded-cli standard — прежний golden, '
      'секции нет', () {
    final text = composeSystemPrompt(
      inputs(profile: 'embedded-cli', tools: allTools),
    );

    expect(
      systemPromptSections(inputs(profile: 'embedded-cli', tools: allTools)),
      isNot(contains('tools.exec_background')),
    );
    expect(text, golden('embedded-cli-standard'));
    expect(text, isNot(contains('run_in_background')));
    expect(text, isNot(contains('job_output')));
  });

  test('с job_output и job_kill секция идёт сразу после tools/exec', () {
    final sections = systemPromptSections(
      inputs(profile: 'embedded-cli', tools: {...allTools, ...jobTools}),
    );

    final exec = sections.indexOf('tools.exec');
    expect(exec, greaterThanOrEqualTo(0));
    expect(sections[exec + 1], 'tools.exec_background');
  });

  test('секция называет все три элемента фонового режима', () {
    final text = composeSystemPrompt(
      inputs(profile: 'embedded-cli', tools: {...allTools, ...jobTools}),
    );

    expect(text, contains('run_in_background'));
    expect(text, contains('job_output'));
    expect(text, contains('job_kill'));
  });

  test('embedded-cli standard с job_* инструментами совпадает с golden '
      'embedded-cli-standard-jobs.txt', () {
    final text = composeSystemPrompt(
      inputs(profile: 'embedded-cli', tools: {...allTools, ...jobTools}),
    );

    final file = File(
      corePath('test/prompts/golden/embedded-cli-standard-jobs.txt'),
    );
    if (update) {
      file
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
    }
    expect(file.existsSync(), isTrue, reason: 'запустите с UPDATE_GOLDEN=1');
    expect(text, file.readAsStringSync());
  });

  test('одинаковые входы дают одинаковые байты (PR-3)', () {
    final tools = {...allTools, ...jobTools};
    expect(
      composeSystemPrompt(inputs(profile: 'embedded-cli', tools: tools)),
      composeSystemPrompt(inputs(profile: 'embedded-cli', tools: tools)),
    );
  });

  group('на уровне сессии', () {
    Future<String> firstPrompt({required bool enabled}) async {
      final source = LayeredConfigSource(
        withValues(windowedValues(baseValues()), {
          'jobs': {'enabled': enabled},
        }),
      );
      final rig = SubagentRig(
        profile: 'embedded-app-desktop',
        baseEnv: SpawningEnv(),
        gate: FakeGate(),
        source: source,
        narrow: {HostCapability.fileListing: const CapabilityOff('тест')},
        scripts: {
          'go': [replyStep('ok')],
        },
      );
      await rig.open();
      await rig.run('go');
      return rig.contexts.first.systemPrompt;
    }

    test('jobs.enabled: true — в промпте сессии секция фона', () async {
      final prompt = await firstPrompt(enabled: true);

      expect(prompt, contains('run_in_background'));
      expect(prompt, contains('job_output'));
      expect(prompt, contains('job_kill'));
    });

    test(
      'jobs.enabled: false — секции нет, промпт без упоминаний фона',
      () async {
        final prompt = await firstPrompt(enabled: false);

        expect(prompt, isNot(contains('run_in_background')));
        expect(prompt, isNot(contains('job_output')));
        expect(prompt, isNot(contains('job_kill')));
      },
    );
  });
}
