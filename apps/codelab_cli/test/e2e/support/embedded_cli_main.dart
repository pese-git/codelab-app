// Тестовая точка входа CLI для e2e с `CODELAB_E2E_AGENT=embedded` (design.md
// change `add-embedded-agent-mode`, D8, D10; testing-quality «Встроенный
// режим в e2e и conformance»).
//
// Почему отдельная точка входа: `bin/codelab.dart` открывает встроенного
// агента настоящим `localEmbeddedAgentOpener` — с конфигом, ключом и сетью, а
// e2e нужен детерминированный сценарий модели. `package:codelab_embedded/
// testing.dart` рабочий код не импортирует (правило сторожа), поэтому
// открыватель со сценарием подставляется здесь, в тестах, через шов
// `runCodelab(embeddedOpener:)`. Остальное — тот же `runCodelab`, что у
// рабочего бинаря.
//
// Как использовать: kernel этого файла запускает `CliProcess.kernel()` в
// варианте `embedded`; тест задаёт окружение (см. `E2eCliLaunch.environment`):
// * `CODELAB_E2E_LLM_SCRIPT` — путь к файлу `test/e2e/llm_scripts/<режим>.json`
//   (обязательно);
// * `CODELAB_E2E_PERMISSION_MODE` — режим разрешений сессии (необязательно);
// * `CODELAB_E2E_MODELS` — модели каталога `provider/model` через запятую;
// * `CODELAB_E2E_SESSIONS_DIR` — журнал сессий, иначе `$CODELAB_HOME/sessions`;
// * `CODELAB_E2E_PROCESS_PROBE` — `1` включает настоящую пробу локального
//   процесса (`localProcessProbe: true`): восстановление после сбоя проверяет
//   живость `ownerPid` и `pid` фоновых задач (design.md change
//   `add-background-jobs`, D17.1). Иначе проба выключена, исход `unknown` —
//   умолчание остальных e2e не меняется;
// * `CODELAB_E2E_EXEC_THROUGH_CLIENT` — `1` включает `execThroughClient: true`
//   сценарного открывателя: команды агента идут через `terminal/*` клиента CLI
//   (change `show-embedded-exec-output`, D3, D8). Рабочий бинарь включает флаг
//   сам (composition root); сценарный открыватель по умолчанию его не задаёт,
//   чтобы остальные e2e не меняли путь исполнения;
// * `CODELAB_E2E_AGENT_LOG` — `1` пишет лог встроенного агента в stderr
//   (`CliEmbeddedLogger`): тест проверяет по нему выбор исполнения команд
//   (`acp.session.execution`, D10). Без переменной лог агента молчит.
import 'dart:convert';
import 'dart:io';

import 'package:codelab_cli/codelab_cli.dart';
import 'package:codelab_embedded/testing.dart';

Future<void> main(List<String> args) async {
  final environment = Platform.environment;
  final scriptPath = environment['CODELAB_E2E_LLM_SCRIPT'];
  if (scriptPath == null) {
    stderr.writeln('embedded_cli_main: CODELAB_E2E_LLM_SCRIPT is not set');
    exit(2);
  }
  final script =
      jsonDecode(File(scriptPath).readAsStringSync()) as Map<String, Object?>;
  final home = environment['CODELAB_HOME'];
  if (home == null) {
    stderr.writeln('embedded_cli_main: CODELAB_HOME is not set');
    exit(2);
  }
  final models = environment['CODELAB_E2E_MODELS'];
  final opener = scriptedEmbeddedAgentOpener(
    llm: Map<String, Object?>.from(script['llm']! as Map),
    codelabHome: home,
    logger: environment['CODELAB_E2E_AGENT_LOG'] == '1'
        ? CliEmbeddedLogger(stderr)
        : const CliEmbeddedLogger.silent(),
    permissionMode: environment['CODELAB_E2E_PERMISSION_MODE'],
    sessionsDir: environment['CODELAB_E2E_SESSIONS_DIR'] ?? '$home/sessions',
    models: models == null ? const [] : models.split(','),
    localProcessProbe: environment['CODELAB_E2E_PROCESS_PROBE'] == '1',
    execThroughClient: environment['CODELAB_E2E_EXEC_THROUGH_CLIENT'] == '1',
  );
  // `exit`, а не `exitCode`: подписки на stdin и сигналы держали бы процесс
  // живым после завершения клиента (как в `bin/codelab.dart`).
  exit(
    await runCodelab(args, environment: environment, embeddedOpener: opener),
  );
}
