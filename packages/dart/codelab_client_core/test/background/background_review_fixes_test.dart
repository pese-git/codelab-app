// Красные тесты исправлений ревью change `stream-background-job-output`
// (D17, D20, Q22): инкрементальный join меток, `truncated` только по пропуску,
// границы `_evicted` и очереди догона по объёму.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_client_core/src/background/background_events.dart';
import 'package:codelab_client_core/src/background/background_output_buffer.dart';
import 'package:codelab_client_core/src/background/background_outputs.dart';
import 'package:codelab_client_core/src/transcript/background_projection.dart';
import 'package:codelab_client_core/src/transcript/transcript_projector.dart';
import 'package:test/test.dart';

import '../support/background_agent.dart';
import '../support/background_scenario.dart';
import '../support/terminal_view_rig.dart';

Map<String, Object?> _label(String jobId, {String? state}) => {
  'codelab': {
    'background': {'jobId': jobId, 'kind': 'local', 'state': ?state},
  },
};

BackgroundOutputEvent _output(String jobId) => BackgroundOutputEvent(
  sessionId: 's-1',
  jobId: jobId,
  offset: 0,
  text: 'o\n',
  bytes: 2,
);

BackgroundExitEvent _exit(String jobId) =>
    BackgroundExitEvent(sessionId: 's-1', jobId: jobId, state: 'exited');

void main() {
  late TerminalViewRig rig;

  setUp(() async => rig = await TerminalViewRig.start());
  tearDown(() => rig.dispose());

  group('BackgroundOutputs.sync', () {
    test('перечитывает метки только ходов, чей объект сменился', () async {
      final outputs = BackgroundOutputs(negotiated: () => true);
      rig.toolCall('c1', const [], meta: _label('j1'));
      await rig.nextTurn();
      rig.toolCall('c2', const [], meta: _label('j2'));

      outputs.sync(rig.session);
      expect(outputs.turnScans, 2);

      outputs.sync(rig.session);
      expect(outputs.turnScans, 2, reason: 'ни один ход не менялся');

      rig.toolCallUpdate('c2', status: ToolCallStatus.completed);
      outputs.sync(rig.session);
      expect(outputs.turnScans, 3, reason: 'изменился только последний ход');
    });

    test('вытесненная задача, чьего вызова больше нет, забывается', () {
      final outputs = BackgroundOutputs(negotiated: () => true, maxFinished: 1);
      rig.toolCall('c1', const [], meta: _label('j1'));
      rig.toolCall('c2', const [], meta: _label('j2'));
      outputs.sync(rig.session);
      outputs.applyExit(_exit('j1'));
      outputs.applyExit(_exit('j2'));
      expect(outputs.projection.jobs.containsKey('j1'), isTrue);

      // Реплей без вызова j1: запись о вытеснении больше не нужна.
      rig.toolCall('c3', const [], meta: _label('j3'));
      outputs.sync(rig.session.copyWith(turns: const []));
      expect(outputs.projection.jobs.containsKey('j1'), isFalse);
    });
  });

  group(
    'предел завершённых задач по метке реплея (D7 bound-background-job-memory)',
    () {
      // Задачи приняли вывод вживую, затем реплей `session/load` перезапущенного
      // агента принёс метки `interrupted`, а `exit` не придёт.
      Future<BackgroundOutputs> replayedAsInterrupted(int count) async {
        final outputs = BackgroundOutputs(negotiated: () => true);
        for (var i = 1; i <= count; i++) {
          rig.toolCall('c$i', const [], meta: _label('j$i'));
        }
        outputs.sync(rig.session);
        for (var i = 1; i <= count; i++) {
          outputs.applyOutput(_output('j$i'));
        }
        outputs.publish();
        await rig.nextTurn();
        for (var i = 1; i <= count; i++) {
          rig.toolCall(
            'r$i',
            const [],
            meta: _label('j$i', state: 'interrupted'),
          );
        }
        outputs.sync(rig.session);
        return outputs;
      }

      test('33 задачи с меткой interrupted: самая ранняя вытеснена', () async {
        final outputs = await replayedAsInterrupted(33);
        const unavailable = BackgroundJobOutputView.unavailable();
        expect(outputs.projection.jobs['j1']?.output, unavailable);
        for (var i = 2; i <= 33; i++) {
          expect(
            outputs.projection.jobs['j$i']?.output,
            isA<BackgroundJobOutputViewAvailable>(),
            reason: 'задача $i',
          );
        }
      });

      test('exit после метки не учитывается второй раз', () async {
        final outputs = await replayedAsInterrupted(32);
        outputs.applyExit(_exit('j1'));
        // 32 учтены: ни одна не вытеснена, повторный учёт j1 дал бы 33.
        for (var i = 1; i <= 32; i++) {
          expect(
            outputs.projection.jobs['j$i']?.output,
            isA<BackgroundJobOutputViewAvailable>(),
            reason: 'задача $i',
          );
        }
      });

      test('метка после exit не учитывается второй раз', () async {
        final outputs = BackgroundOutputs(negotiated: () => true);
        for (var i = 1; i <= 32; i++) {
          rig.toolCall('c$i', const [], meta: _label('j$i'));
        }
        outputs.sync(rig.session);
        for (var i = 1; i <= 32; i++) {
          outputs.applyOutput(_output('j$i'));
          outputs.applyExit(_exit('j$i'));
        }
        await rig.nextTurn();
        for (var i = 1; i <= 32; i++) {
          rig.toolCall('r$i', const [], meta: _label('j$i', state: 'exited'));
        }
        outputs.sync(rig.session);
        for (var i = 1; i <= 32; i++) {
          expect(
            outputs.projection.jobs['j$i']?.output,
            isA<BackgroundJobOutputViewAvailable>(),
            reason: 'задача $i',
          );
        }
      });
    },
  );

  group('BackgroundOutputBuffer', () {
    test('exit с outputBytes больше принятого не ставит truncated', () {
      final buffer = BackgroundOutputBuffer()..applyOutput(0, 'a\n', 2);
      buffer.applyExit(const BackgroundExit(exitCode: 0), outputBytes: 100);
      expect(buffer.snapshot.truncated, isFalse);
      expect(buffer.snapshot.text, 'a\n');
    });
  });

  group('TranscriptProjector и фоновые метки', () {
    test('смена вывода чужой задачи не перепроецирует ход без меток', () {
      rig.toolCall('plain', const []);
      final projector = TranscriptProjector()..apply(rig.session);
      final items = projector.items;

      final changed = projector.apply(
        rig.session,
        background: BackgroundProjection(
          negotiated: true,
          jobs: {
            'other': const LocalBackgroundView(
              output: BackgroundJobOutputView.unavailable(),
              canStop: false,
            ),
          },
        ),
      );

      expect(changed, isFalse);
      expect(projector.items, same(items));
    });

    test(
      'смена вывода задачи хода A оставляет элементы хода B прежними',
      () async {
        rig.toolCall('a', const [], meta: _label('j1'));
        await rig.nextTurn();
        rig.toolCall('b', const []);
        final projector = TranscriptProjector()
          ..apply(
            rig.session,
            background: const BackgroundProjection(negotiated: true),
          );
        final before = toolItem(projector.items, 'b');

        final changed = projector.apply(
          rig.session,
          background: BackgroundProjection(
            negotiated: true,
            jobs: {
              'j1': const LocalBackgroundView(
                output: BackgroundJobOutputView.available(
                  text: 'x',
                  truncated: false,
                  status: TerminalStatusView.running(),
                ),
                canStop: true,
              ),
            },
          ),
        );

        expect(changed, isTrue);
        expect(
          toolItem(projector.items, 'a').details!.backgroundOutput,
          isNotNull,
        );
        expect(toolItem(projector.items, 'b'), same(before));
      },
    );
  });

  scenario('догон до регистрации сессии ограничен по объёму: лишнее '
      'отбрасывается с диагностикой без текста', (s) async {
    final load = s.agent.next(sessionLoadMethod);
    final loading = s.workspace.loadSession(
      const SessionId('s2'),
      cwd: '/work',
    );
    final request = await load;
    final chunk = 'x' * (60 * 1024);
    // 40 кусков по 60 КиБ = 2,4 МиБ, число событий далеко от 1024.
    for (var i = 0; i < 40; i++) {
      s.agent.output(
        sessionId: 's2',
        toolCallId: 'c2',
        jobId: 'j2',
        offset: i * chunk.length,
        text: chunk,
      );
    }
    await pumpMicrotasks();
    s.agent.update('s2', replayCall('c2', jobId: 'j2'));
    s.agent.respond(request, const <String, Object?>{});
    await loading;
    await s.settle();

    final dropped = [
      for (final entry in s.agent.logger.where('background.dropped'))
        entry.context['reason'],
    ];
    expect(dropped, contains('pending_overflow'));
    for (final entry in s.agent.logger.entries) {
      expect(entry.context.toString(), isNot(contains('xxxx')));
    }
  }, capabilities: backgroundLoadCapabilities);
}
