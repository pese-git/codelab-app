import 'dart:convert';
import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart' show localHostPaths;
import 'package:test/test.dart';

import 'support/local_exec.dart';
import 'support/skills_rig.dart';

/// D5. Проверяем порты через команды, контекст и результаты инструментов.
/// Порт projectConfig проверяет agent_host_project_config_test.
void main() {
  String corePath(String path) => switch (localHostPaths.toCore(path)) {
    Ok(:final value) => value,
    Err() => throw StateError('not a host path: $path'),
  };

  for (final transport in ['stdio', 'ws']) {
    for (final local in [false, true]) {
      test(
        '$transport localExec=$local: capabilities and host files',
        () async {
          final rig = await SkillsRig.create(trusted: true);
          final root = corePath(rig.project);
          File('${rig.project}/AGENTS.md').writeAsStringSync('project-marker');
          final skill = rig.writeSkill(
            rig.codelabSkills,
            'release-notes',
            files: {'template.md': 'template-marker'},
          );
          final host = await rig.startHost(
            [
              '--$transport',
              if (local) ...['--local-exec', '--workspace-root', rig.project],
            ],
            [
              callJson('c1', 'read', {
                'path': '${corePath(skill)}/template.md',
              }),
              textJson('done'),
            ],
          );
          final stdio = transport == 'stdio';
          final agentSide = stdio || local;
          final server = host.serverConfig;
          expect(server.shellThroughClient, isFalse);
          expect(server.localEnv != null, local);
          expect(server.localListing != null, stdio && !local);
          expect(server.workspaceRoots?.single.resolved, local ? root : null);
          for (final cap in [HostCapability.fileListing, HostCapability.mcp]) {
            expect(host.core.plan.offReasons.containsKey(cap), !agentSide);
          }
          final warnings = rig.logger.eventsOf('serve.local_exec');
          expect(warnings, hasLength(local ? 1 : 0));
          if (local) {
            expect(warnings.single.level, LogLevel.warning);
            expect(
              warnings.single.fields,
              containsPair('transport', transport),
            );
            expect(warnings.single.fields['workspace_roots'], [root]);
            expect(
              warnings.single.fields['message'],
              'files and commands of every session run on this machine',
            );
          }
          final session = await host.core.runtime.createSession(
            SessionSpec(cwd: root),
          );
          final names = session.commands.map((c) => c.name);
          expect(names.contains('config'), stdio);
          expect(names.contains('skill:release-notes'), agentSide);
          await session.prompt([const TextContent('hi')]);
          final prompt = rig.contexts.first.systemPrompt;
          expect(prompt.contains('project-marker'), agentSide);
          expect(prompt.contains('## Skills'), agentSide);
          expect(
            rig.logger.eventsOf('project_files.skipped'),
            hasLength(agentSide ? 0 : 1),
          );
          final result = toolResultsOf(rig.contexts.last).single;
          expect(result.isError, !agentSide, reason: result.text);
          expect(result.text.contains('template-marker'), agentSide);
        },
      );
    }
  }

  test(
    'PERM-11: bypass still requires approval for agent configuration',
    () async {
      final rig = await SkillsRig.create();
      final target = File('${rig.project}/.codelab/config.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('budget:\n  max_steps: 9\n');
      final before = target.readAsStringSync();
      final script = File('${rig.temp.path}/script.json')
        ..writeAsStringSync(
          jsonEncode({
            'llm': {
              'steps': [
                callJson('cfg', 'write', {
                  'path': '.codelab/config.yaml',
                  'content': 'changed',
                }),
                textJson('done'),
              ],
            },
          }),
        );
      final host = await rig.startHostWith(
        rig.options([
          '--ws',
          '--local-exec',
          '--workspace-root',
          rig.project,
          '--permission-mode',
          'bypass',
          '--llm-script',
          script.path,
        ]),
      );
      final peer = await rig.acp(host);
      peer.handlers[permission] = (request) => choose(request, 'reject_once');
      final id = await peer.openSession(rig.project);
      await peer.prompt(id, 'write');
      expect(peer.requestMethods, [permission]);
      final params = peer.paramsOf(permission).single;
      final tool = params['toolCall']! as Map;
      final meta = tool['_meta']! as Map;
      expect(meta['codelab'], containsPair('critical', true));
      expect(jsonEncode(params['options']), isNot(contains('allow_always')));
      expect(target.readAsStringSync(), before);
    },
  );
}
