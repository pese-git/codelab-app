import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;
import 'package:codelab_agent_acp/src/background_extension.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import 'support/background_support.dart';

/// Память отправителя потока `background` (change
/// `bound-background-job-memory`, D5; agent-acp-server «Память фоновых задач на
/// стороне ACP-сервера»).
///
/// Почему отдельный файл от `background_extension_test.dart`: тот проверяет
/// провод через `ServerHarness`, а число потоков отправителя наружу не видно
/// (только `streamCount`, `@visibleForTesting`), поэтому здесь отправитель
/// строится напрямую. Менеджер настоящий (`SessionBackgroundJobs` — final
/// класс над `JobManager`), процессы — [ControlledProcess]; у отправителя
/// собственные часы, чтобы окно 50 мс шло независимо от часов менеджера.
void main() {
  const outputMethod = '_codelab/background/output';
  const exitMethod = '_codelab/background/exit';

  group('память отправителя (bound-background-job-memory, D5)', () {
    late FakeClock managerClock;
    late FakeClock senderClock;
    late JobManager manager;
    late SessionBackgroundJobs host;
    late List<acp.JsonRpcMessage> sent;
    late bool active;
    late BackgroundOutputSender sender;
    late RecordingLogger senderLog;
    var jobSeq = 0;

    setUp(() {
      managerClock = FakeClock();
      senderClock = FakeClock();
      manager = JobManager(
        clock: managerClock,
        ids: SequentialIdGenerator(),
        logger: RecordingLogger(clock: managerClock),
        maxRunning: 4,
        bufferBytes: 65536,
      );
      host = SessionBackgroundJobs(manager);
      sent = [];
      active = true;
      jobSeq = 0;
      senderLog = RecordingLogger(clock: senderClock);
      sender = BackgroundOutputSender(
        jobs: host,
        clock: senderClock,
        sessionId: 's1',
        send: sent.add,
        isActive: () => active,
        logger: senderLog,
      );
    });

    tearDown(() => sender.dispose());

    Future<(JobSnapshot, ControlledProcess)> startJob() async {
      final process = ControlledProcess();
      final call = 'call_${jobSeq++}';
      final result = await manager.start(
        JobSpec(
          toolCallId: call,
          command: 'cmd',
          cwd: '/proj',
          maxDuration: const Duration(minutes: 10),
        ),
        process,
      );
      return ((result as Ok<JobSnapshot, String>).value, process);
    }

    /// Вывод выходит из буфера кольца по простою 250 мс (`idleFlush`, часы
    /// менеджера), и только тогда менеджер подаёт сигнал `outputChanged`.
    Future<void> emitFlushed(ControlledProcess process, String text) async {
      process.emit(text);
      await pumpEventQueue();
      await managerClock.elapse(const Duration(milliseconds: 250));
      await pumpEventQueue();
    }

    /// Процесс выходит; менеджер завершает задачу, отправитель узнаёт итог
    /// (`JobSettled`), затем уведомление подтверждается — менеджер может
    /// забыть задачу.
    Future<void> finish(JobSnapshot job, ControlledProcess process) async {
      process.exit(0);
      await pumpEventQueue();
      await managerClock.elapse(const Duration(seconds: 1));
      sender.settled(host.lookup(job.id)!);
      manager.acknowledgeNotice(job.id);
    }

    /// Менеджер забывает завершённые задачи: ещё 32 завершённых с
    /// подтверждёнными уведомлениями вытесняют самую раннюю.
    Future<void> forgetByOthers() async {
      for (var i = 0; i < 32; i++) {
        final (other, p) = await startJob();
        p.exit(0);
        await pumpEventQueue();
        await managerClock.elapse(const Duration(seconds: 1));
        manager.acknowledgeNotice(other.id);
      }
    }

    List<Map<String, Object?>> only(String method) => [
      for (final m in sent)
        if (m is acp.JsonRpcNotification && m.method == method)
          m.params! as Map<String, Object?>,
    ];

    test('таймер и очистка потоков обходятся без снимка задачи', () async {
      final (job, process) = await startJob();
      sender.started(job);
      sender.arm(job.id);
      await emitFlushed(process, 'a');
      await emitFlushed(process, 'b');
      expect(only(outputMethod), hasLength(1));

      // Контроль: снимок через lookup действительно читает pid.
      final beforeLookup = process.pidReads;
      expect(host.lookup(job.id), isNotNull);
      expect(process.pidReads, greaterThan(beforeLookup));

      final beforeTimer = process.pidReads;
      await senderClock.elapse(backgroundOutputInterval);
      final timerReads = process.pidReads - beforeTimer;
      final (other, _) = await startJob();
      final beforeSweep = process.pidReads;
      sender.started(other);
      final sweepReads = process.pidReads - beforeSweep;

      expect(only(outputMethod).map((m) => m['text']), ['a', 'b']);
      expect(sender.streamCount, 2);
      expect((timer: timerReads, sweep: sweepReads), (timer: 0, sweep: 0));
    });

    test('40 задач подряд: у каждой свои output и один exit, потоков не '
        'больше, чем задач у менеджера (+1 до следующего события), без '
        'StateError', () async {
      for (var i = 0; i < 40; i++) {
        final (job, process) = await startJob();
        sender.started(job);
        sender.arm(job.id);
        process.emit('line $i\n');
        await pumpEventQueue();
        await finish(job, process);
        await pumpEventQueue();
        expect(
          sender.streamCount,
          lessThanOrEqualTo(host.list().length + 1),
          reason: 'после задачи ${i + 1}',
        );
      }

      expect(only(outputMethod), hasLength(40));
      expect(only(exitMethod), hasLength(40));
      expect(
        {for (final e in only(exitMethod)) e['jobId']},
        hasLength(40),
        reason: 'exit каждой задачи ровно один',
      );
      // Догон — допустимое «следующее событие»: после него потоков не больше,
      // чем задач у менеджера.
      sender.catchUp();
      expect(host.list(), hasLength(32));
      expect(sender.streamCount, lessThanOrEqualTo(32));
      expect(
        senderLog.eventsOf('acp.background.exit_dropped'),
        isEmpty,
        reason: 'у вооружённого потока exit не теряется',
      );
    });

    test('забытая задача с отложенным выводом: по окну срез не '
        'запрашивается, один exit, поток удалён', () async {
      final (job, process) = await startJob();
      sender.started(job);
      sender.arm(job.id);
      await emitFlushed(process, 'a');
      await emitFlushed(process, 'b'); // попадает в окно 50 мс, ждёт таймера
      expect(only(outputMethod), hasLength(1));
      await finish(job, process); // exit держится: вывод ещё не ушёл
      expect(only(exitMethod), isEmpty);

      // Менеджер забывает задачу, пока окно не сработало.
      for (var i = 0; i < 32; i++) {
        final (other, p) = await startJob();
        p.exit(0);
        await pumpEventQueue();
        await managerClock.elapse(const Duration(seconds: 1));
        manager.acknowledgeNotice(other.id);
      }
      expect(host.lookup(job.id), isNull);

      await senderClock.elapse(backgroundOutputInterval);

      expect(only(outputMethod), hasLength(1), reason: 'срез не запрашивался');
      final exits = only(exitMethod);
      expect(exits, hasLength(1));
      expect(exits.single['jobId'], job.id);
      expect(exits.single['state'], 'exited');
      expect(sender.streamCount, 0);
    });

    test('забытая задача без согласия (соединение неактивно): поток удалён '
        'без exit', () async {
      final (job, process) = await startJob();
      sender.started(job);
      sender.arm(job.id);
      await emitFlushed(process, 'a');
      await emitFlushed(process, 'b');
      await finish(job, process);
      active = false;
      for (var i = 0; i < 32; i++) {
        final (other, p) = await startJob();
        p.exit(0);
        await pumpEventQueue();
        await managerClock.elapse(const Duration(seconds: 1));
        manager.acknowledgeNotice(other.id);
      }

      await senderClock.elapse(backgroundOutputInterval);

      expect(only(exitMethod), isEmpty);
      expect(sender.streamCount, 0);
    });

    test('поток задачи, запущенной без согласия клиента (arm не звали), '
        'чистится после её забывания', () async {
      final (job, process) = await startJob();
      sender.started(job); // arm не будет: клиент без `background`
      await finish(job, process);
      for (var i = 0; i < 32; i++) {
        final (other, p) = await startJob();
        p.exit(0);
        await pumpEventQueue();
        await managerClock.elapse(const Duration(seconds: 1));
        manager.acknowledgeNotice(other.id);
      }
      expect(host.lookup(job.id), isNull);
      expect(sender.streamCount, 1);

      final (next, _) = await startJob();
      sender.started(next); // JobStarted другой задачи — повод почистить

      expect(sender.streamCount, 1, reason: 'только next');
      expect(sent, isEmpty);
    });

    test('обрыв соединения и забывание: exit молча не теряется, а пишется '
        'acp.background.exit_dropped (reason: reset) без команды и вывода; '
        'клиент получает итог по метке реплея session/load '
        '(D5, D7)', () async {
      final (job, process) = await startJob();
      sender.started(job);
      sender.arm(job.id);
      await emitFlushed(process, 'secret-output');
      sender.reset(); // обрыв соединения
      await finish(job, process); // settled приходит уже без вооружения
      await forgetByOthers();
      expect(host.lookup(job.id), isNull);
      sent.clear();

      final (next, _) = await startJob();
      sender.started(next); // событие, на котором идёт чистка

      expect(sender.streamCount, 1, reason: 'только next');
      expect(only(exitMethod), isEmpty);
      final dropped = senderLog.eventsOf('acp.background.exit_dropped');
      expect(dropped, hasLength(1));
      expect(dropped.single.fields, {
        'session_id': 's1',
        'job_id': job.id,
        'reason': 'reset',
      });

      // Новое соединение: догон забытой задачи не видит, второго лога нет.
      sender.catchUp();
      expect(only(exitMethod), isEmpty);
      expect(senderLog.eventsOf('acp.background.exit_dropped'), hasLength(1));
    });

    test(
      'задача забыта до arm: exit не уходит, лог reason: not_armed',
      () async {
        final (job, process) = await startJob();
        sender.started(job); // arm не будет
        await finish(job, process);
        await forgetByOthers();

        final (next, _) = await startJob();
        sender.started(next);

        expect(only(exitMethod), isEmpty);
        final dropped = senderLog.eventsOf('acp.background.exit_dropped');
        expect(dropped, hasLength(1));
        expect(dropped.single.fields['reason'], 'not_armed');
        expect(dropped.single.fields['job_id'], job.id);
      },
    );

    test('соединение без согласия (неактивно): забытая задача без arm не пишет '
        'лог exit_dropped', () async {
      active = false;
      final (job, process) = await startJob();
      sender.started(job);
      await finish(job, process);
      await forgetByOthers();

      final (next, _) = await startJob();
      sender.started(next);

      expect(only(exitMethod), isEmpty);
      expect(senderLog.eventsOf('acp.background.exit_dropped'), isEmpty);
    });

    test('exit удержан holdExit и задача забыта: releaseExit даёт ровно один '
        'exit и удаляет поток', () async {
      final (job, process) = await startJob();
      sender.started(job);
      sender.arm(job.id);
      sender.holdExit();
      await finish(job, process);
      expect(only(exitMethod), isEmpty);
      await forgetByOthers();
      final (next, _) = await startJob();
      sender.started(next); // сторожевая чистка не трогает удержанный exit
      expect(only(exitMethod), isEmpty);

      sender.releaseExit();

      final exits = only(exitMethod);
      expect(exits, hasLength(1));
      expect(exits.single['jobId'], job.id);
      expect(sender.streamCount, 1, reason: 'остался только next');
      sender.releaseExit(); // лишний вызов безвреден
      expect(only(exitMethod), hasLength(1));
    });

    test('удержание не снято и случился reset: счётчик сброшен, exit '
        'нового соединения не блокируется', () async {
      final (job, process) = await startJob();
      sender.started(job);
      sender.arm(job.id);
      sender.holdExit(); // роутер не вызвал after: ответ не ушёл
      await finish(job, process);
      expect(only(exitMethod), isEmpty);

      sender.reset(); // обрыв соединения
      sender.catchUp(); // session/load нового соединения

      expect(only(exitMethod), hasLength(1));
      expect(only(exitMethod).single['jobId'], job.id);
    });
  });
}
