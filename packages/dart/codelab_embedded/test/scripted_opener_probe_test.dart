@TestOn('vm')
library;

import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:codelab_embedded/codelab_embedded.dart';
import 'package:codelab_embedded/testing.dart';
import 'package:test/test.dart';

/// Шов проверки процессов сценарного открывателя (design.md change
/// `add-background-jobs`, D17.1, D13.1 «Проводка»; задача 2.17).
///
/// Почему: сквозному тесту восстановления «сбой агента -> повторное открытие»
/// нужна настоящая `LocalProcessProbe`, чтобы ядро опознало сироту прошлого
/// запуска. Но сценарный открыватель общий для фикстур и журналов, поэтому
/// по умолчанию он проб не создаёт: так прогоны детерминированы (D13.1).
///
/// Что проверяется: через шов `onAssembled` без параметра
/// `localProcessProbe` в `EmbeddedHostServices.processProbe` лежит `null`;
/// с `localProcessProbe: true` — `LocalProcessProbe`.
///
/// Красный до задачи 2.18: параметра `localProcessProbe` у
/// `scriptedEmbeddedAgentOpener` ещё нет (ошибка компиляции).
void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('codelab_opener_probe_');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  /// Открывает агента и возвращает пробу, которую увидела сборка.
  ///
  /// [open] строит открыватель; умолчание проверяется вызовом без параметра
  /// `localProcessProbe` (null-aware аргумента в Dart нет).
  Future<ProcessProbe?> probeSeenByAssembly(
    EmbeddedAgentOpener Function(
      void Function(EmbeddedAgentConfig, EmbeddedHostServices) onAssembled,
    )
    open,
  ) async {
    ProcessProbe? seen;
    final opener = open((_, services) => seen = services.processProbe);
    final agent = await opener(cwd: temp.path, hostProfile: 'embedded-cli');
    await agent.dispose();
    return seen;
  }

  final llm = {
    'steps': [
      {
        'reply': [
          {'text': 'ok'},
        ],
      },
    ],
  };

  test('by default the scripted opener passes no process probe', () async {
    final probe = await probeSeenByAssembly(
      (onAssembled) => scriptedEmbeddedAgentOpener(
        llm: llm,
        codelabHome: '${temp.path}/home',
        logger: RecordingLogger(),
        onAssembled: onAssembled,
      ),
    );
    expect(probe, isNull);
  });

  test('localProcessProbe: true passes a LocalProcessProbe', () async {
    final probe = await probeSeenByAssembly(
      (onAssembled) => scriptedEmbeddedAgentOpener(
        llm: llm,
        codelabHome: '${temp.path}/home',
        logger: RecordingLogger(),
        onAssembled: onAssembled,
        localProcessProbe: true,
      ),
    );
    expect(probe, isA<LocalProcessProbe>());
  });
}
