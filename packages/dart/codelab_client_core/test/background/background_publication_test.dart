// Красные тесты 1.12a change `stream-background-job-output`: публикация
// вывода фоновых задач — окно 100 мс на сессию, `exit` сразу, вывод не делает
// сессию непрочитанной и не пишет снимок восстановления, таймер окна
// отменяется владельцем. Spec acp-client-kit «Вывод фоновых задач в клиенте»
// (раздел «Публикация»), сценарий «Склейка публикаций и непрочитанность»;
// design.md D17 («Публикация — правило STO», D5, D7 STO); `streaming.md`
// §15.
//
// Время ведёт `ManualTimers` (зона теста): окно сдвигается `elapse`, без
// `Future.delayed` (`testing.md` §20).
//
// Красные до 1.13a: сейчас каждое применённое уведомление публикуется сразу
// (без окна), а представление не попадает в `ToolCallView`.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

import '../support/background_agent.dart';
import '../support/background_scenario.dart';

BackgroundJobOutputView _running(String text) =>
    BackgroundJobOutputView.available(
      text: text,
      truncated: false,
      status: const TerminalStatusView.running(),
    );

/// `s1` с завершённым ходом и работающей задачей, затем активной становится
/// `s2`: `s1` остаётся неактивной и без идущего хода.
Future<void> _backgroundSession(Scenario s) async {
  s.startLocalJob();
  await s.finishTurn();
  await s.agent.newSession('s2');
  await s.settle();
}

void main() {
  scenario('три output внутри окна: первый сразу, остальные одной '
      'публикацией в конце окна; revision растёт, status и isUnread не '
      'меняются', (s) async {
    await _backgroundSession(s);
    final before = s.session.current;
    expect(before.isUnread, isFalse, reason: 'предусловие');
    final log = s.watch();

    s.agent.output(offset: 0, text: 'a\n');
    await pumpMicrotasks();
    expect(log.count, 1, reason: 'первое после паузы — сразу');
    expect(s.output(), _running('a\n'));

    s.agent.output(offset: 2, text: 'b\n');
    s.agent.output(offset: 4, text: 'c\n');
    s.agent.output(offset: 6, text: 'd\n');
    await pumpMicrotasks();
    expect(log.count, 1, reason: 'внутри окна публикаций нет');
    expect(s.output(), _running('a\n'));

    s.timers.elapse(publishWindow);
    await pumpMicrotasks();

    expect(log.count, 2, reason: 'одна публикация в конце окна');
    expect(s.output(), _running('a\nb\nc\nd\n'));
    expect(s.session.current.revision, before.revision + 2);
    expect(s.session.current.status, before.status);
    expect(s.session.current.isUnread, isFalse);
    expect(
      s.workspace.current.sessions
          .firstWhere((x) => x.id.value == 's1')
          .isUnread,
      isFalse,
    );
  });

  scenario('публикация в конце окна открывает следующее окно: не чаще '
      'раза за 100 мс', (s) async {
    await _backgroundSession(s);
    final log = s.watch();
    s.agent.output(offset: 0, text: 'a\n');
    s.agent.output(offset: 2, text: 'b\n');
    await pumpMicrotasks();
    s.timers.elapse(publishWindow);
    await pumpMicrotasks();
    expect(log.count, 2, reason: 'предусловие');

    s.agent.output(offset: 4, text: 'c\n');
    await pumpMicrotasks();
    expect(log.count, 2, reason: 'окно после публикации ещё открыто');

    s.timers.elapse(publishWindow);
    await pumpMicrotasks();
    expect(log.count, 3);
    expect(s.output(), _running('a\nb\nc\n'));
  });

  scenario('после паузы длиннее окна следующее уведомление снова '
      'публикуется сразу', (s) async {
    await _backgroundSession(s);
    final log = s.watch();
    s.agent.output(offset: 0, text: 'a\n');
    await pumpMicrotasks();
    s.timers.elapse(publishWindow);
    s.timers.elapse(publishWindow);
    await pumpMicrotasks();
    final before = log.count;

    s.agent.output(offset: 2, text: 'b\n');
    await pumpMicrotasks();

    expect(log.count, before + 1);
    expect(s.output(), _running('a\nb\n'));
  });

  scenario('exit применяется без ожидания окна и несёт отложенный текст', (
    s,
  ) async {
    await _backgroundSession(s);
    final log = s.watch();
    s.agent.output(offset: 0, text: 'a\n');
    s.agent.output(offset: 2, text: 'b\n');
    await pumpMicrotasks();
    expect(log.count, 1, reason: 'предусловие: «b» отложен');

    s.agent.exit(state: 'exited', exitCode: 0, outputBytes: 4);
    await pumpMicrotasks();

    expect(log.count, 2, reason: 'exit — сразу, без elapse');
    expect(
      s.output(),
      const BackgroundJobOutputView.available(
        text: 'a\nb\n',
        truncated: false,
        status: TerminalStatusView.exited(exitCode: 0),
      ),
    );
    expect(s.call()!.canStopBackground, isFalse);

    s.timers.elapse(publishWindow);
    await pumpMicrotasks();
    expect(
      log.count,
      2,
      reason: 'отложенного больше нет: лишней публикации нет',
    );
  });

  scenario('дубль и неверная форма внутри окна не открывают публикацию', (
    s,
  ) async {
    await _backgroundSession(s);
    s.agent.output(offset: 0, text: 'a\n');
    await pumpMicrotasks();
    s.timers.elapse(publishWindow);
    await pumpMicrotasks();
    final log = s.watch();

    s.agent.output(offset: 0, text: 'a\n');
    s.agent.output(offset: -1, text: 'x');
    await pumpMicrotasks();
    s.timers.elapse(publishWindow);
    await pumpMicrotasks();

    expect(log.count, 0);
  });

  scenario('вывод неактивной сессии без хода не меняет status и isUnread', (
    s,
  ) async {
    await _backgroundSession(s);
    final before = s.session.current;

    s.agent.output(offset: 0, text: 'building…\n');
    await s.settle();
    s.agent.exit(state: 'exited', exitCode: 0);
    await s.settle();

    expect(s.session.current.revision, greaterThan(before.revision));
    expect(s.session.current.status, before.status);
    expect(s.session.current.isUnread, isFalse);
    expect(
      s.workspace.current.sessions
          .firstWhere((x) => x.id.value == 's1')
          .isUnread,
      isFalse,
    );
  });

  scenario('вывод и выход фоновой задачи не пишут снимок восстановления', (
    s,
  ) async {
    await _backgroundSession(s);
    await s.workspace.flushSnapshot();
    final store = s.agent.snapshots!;
    final writes = store.writes;
    final revision = s.session.current.revision;

    s.agent.output(offset: 0, text: 'a\n');
    s.agent.output(offset: 2, text: 'b\n');
    await s.settle();
    s.agent.exit(state: 'exited', exitCode: 0);
    await s.settle();
    await s.workspace.flushSnapshot();

    expect(
      s.session.current.revision,
      greaterThan(revision),
      reason: 'изменение дошло до представления, иначе проверка пуста',
    );
    expect(store.writes, writes);
  }, withSnapshots: true);

  scenario('таймер окна отменяется при закрытии сессии в клиенте', (s) async {
    s.startLocalJob();
    s.agent.output(offset: 0, text: 'a\n');
    s.agent.output(offset: 2, text: 'b\n');
    await pumpMicrotasks();
    expect(s.timers.pendingFor(publishWindow), 1, reason: 'окно открыто');

    final delete = s.agent.next('_codelab/session/delete');
    final deleting = s.workspace.deleteSession(const SessionId('s1'));
    s.agent.respond(await delete, const <String, Object?>{});
    await deleting;

    expect(s.timers.pendingFor(publishWindow), 0);
    s.timers.elapse(publishWindow); // не должен ни падать, ни публиковать
    await pumpMicrotasks();
  }, capabilities: backgroundDeletableCapabilities);

  scenario('таймер окна отменяется при dispose рабочего пространства', (
    s,
  ) async {
    s.startLocalJob();
    s.agent.output(offset: 0, text: 'a\n');
    s.agent.output(offset: 2, text: 'b\n');
    await pumpMicrotasks();
    expect(s.timers.pendingFor(publishWindow), 1, reason: 'окно открыто');
    final log = s.watch();

    await s.workspace.dispose();

    expect(s.timers.pendingFor(publishWindow), 0);
    s.timers.elapse(publishWindow);
    await pumpMicrotasks();
    expect(log.count, 0, reason: 'после dispose публикаций нет (§9)');
  });
}
