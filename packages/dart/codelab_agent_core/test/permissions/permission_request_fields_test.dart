import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/tools/builtin/edit.dart';
import 'package:codelab_agent_core/src/tools/builtin/exec.dart';
import 'package:codelab_agent_core/src/tools/builtin/write.dart';
import 'package:test/test.dart';

import '../tools/executor_harness.dart';
import '../tools/fake_shell.dart';
import 'fake_gate.dart';
import 'policy_harness.dart';

/// Шаблон «всегда» и метка критического правила в запросе разрешения:
/// `AcpPermissionGate` называет ими варианты и `_meta.codelab.critical`
/// (§7.8, §13.9; design.md change `add-dart-agent-acp-server`, D13).
void main() {
  Future<(PolicyHarness, FakeGate)> harness(ModeId mode) async {
    final memory = MemoryExecutionEnv(cwd: '/proj');
    await memory.writeText('/proj/README.md', '# foo\n');
    final h = await ExecutorHarness.create([
      EditTool(),
      ExecTool(),
      WriteTool(),
    ], base: FakeShellEnv(memory, answering('')));
    final gate = FakeGate((_) => PermissionDecision.rejectOnce);
    return (await PolicyHarness.wrap(h, mode: mode, gate: gate), gate);
  }

  test('an ordinary request names its pattern, no critical label', () async {
    final (p, gate) = await harness(ModeId.standard);

    await p.run('edit', {
      'path': 'README.md',
      'oldText': 'foo',
      'newText': 'bar',
    });

    final request = gate.requests.single;
    expect(request.pattern, 'README.md');
    expect(request.criticalLabel, isNull);
    expect(
      p.logger.eventsOf('permission.asked').single.fields['critical'],
      request.criticalLabel != null,
    );
  });

  test('PERM-11 marks a project config write critical in bypass', () async {
    final (p, gate) = await harness(ModeId.bypass);
    await p.run('write', {'path': '.codelab/config.yaml', 'content': 'x'});

    final request = gate.requests.single;
    expect(request.criticalLabel, 'write to agent configuration');
    expect(request.reason, 'agent configuration: .codelab/config.yaml');
    expect(request.allowAlwaysOffered, isFalse);
  });

  test('PERM-11 shares the label but not the reason with exec', () async {
    final (p, gate) = await harness(ModeId.bypass);
    const path = '.codelab/config.local.yaml';
    await p.run('write', {'path': path, 'content': 'x'});
    await p.run('exec', {'command': 'echo x > $path'}, id: 'call_2');

    expect(gate.requests, hasLength(2));
    expect(gate.requests.first.criticalLabel, 'write to agent configuration');
    expect(gate.requests.last.criticalLabel, gate.requests.first.criticalLabel);
    expect(gate.requests.first.reason, 'agent configuration: $path');
    expect(
      gate.requests.last.reason,
      'critical command: write to agent configuration',
    );
  });

  test('permission.asked reports the critical flag seen by the gate', () async {
    final (config, configGate) = await harness(ModeId.bypass);
    await config.run('write', {'path': '.codelab/agents/x.md', 'content': 'x'});
    final (ordinary, ordinaryGate) = await harness(ModeId.standard);
    await ordinary.run('exec', {'command': 'echo x'});

    for (final (p, gate, expected) in [
      (config, configGate, true),
      (ordinary, ordinaryGate, false),
    ]) {
      final critical = p.logger
          .eventsOf('permission.asked')
          .single
          .fields['critical'];
      expect(critical, expected);
      expect(critical, gate.requests.single.criticalLabel != null);
    }
  });

  test('a critical command carries the label of its rule', () async {
    final (p, gate) = await harness(ModeId.bypass);

    await p.run('exec', {'command': 'rm -rf /'});

    final request = gate.requests.single;
    expect(request.criticalLabel, 'recursive delete of a protected path');
    expect(request.reason, 'critical command: ${request.criticalLabel}');
    expect(request.allowAlwaysOffered, isFalse);
  });

  // Один present() на вызов: представление для ToolCallStarted уже
  // посчитано точкой исполнения, а через ACP-клиента каждый present —
  // кадр fs/read_text_file (§14.8; design.md change
  // `add-dart-agent-acp-server`, D15).
  test('the policy reuses the presentation of the call', () async {
    final memory = MemoryExecutionEnv(cwd: '/proj');
    await memory.writeText('/proj/README.md', '# foo\n');
    final counting = _CountingReads(memory);
    final h = await ExecutorHarness.create([EditTool()], base: counting);
    final gate = FakeGate((_) => PermissionDecision.rejectOnce);
    final p = await PolicyHarness.wrap(h, gate: gate);

    await p.run('edit', {
      'path': 'README.md',
      'oldText': 'foo',
      'newText': 'bar',
    });

    expect(gate.requests.single.diffs, hasLength(1));
    expect(counting.reads, 1);
  });
}

final class _CountingReads implements ExecutionEnv {
  _CountingReads(this.inner);

  final MemoryExecutionEnv inner;
  var reads = 0;

  @override
  String get cwd => inner.cwd;

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) {
    reads++;
    return inner.readText(path, line: line, limit: limit);
  }

  @override
  Future<Result<void, FileError>> writeText(String path, String content) =>
      inner.writeText(path, content);

  @override
  Future<Result<FileStat, FileError>> stat(String path) => inner.stat(path);

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) => inner.exec(command, options);
}
