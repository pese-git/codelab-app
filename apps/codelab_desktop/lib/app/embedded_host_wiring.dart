import 'package:codelab_embedded/codelab_embedded.dart'
    show EmbeddedAgentOpener, EmbeddedProcessLauncher, Logger;
import 'package:codelab_embedded/io.dart'
    show hostProcessLauncher, localEmbeddedAgentOpener;
import 'package:codelab_setup/codelab_setup.dart' show HostPaths;

/// Фабрика открывателя встроенного агента: шов тестов; рабочий код передаёт
/// `localEmbeddedAgentOpener`.
typedef LocalOpenerFactory =
    EmbeddedAgentOpener Function({
      required Map<String, String> environment,
      required Logger logger,
      HostPaths? hostPaths,
      bool execThroughClient,
    });

/// Открыватель встроенного агента и запуск процессов хоста на одних и тех же
/// `environment`, `hostPaths` и логгере.
///
/// Почему: сервер ACP агента и раннер терминалов клиента обязаны исполнять
/// команды в одном окружении и с одним стилем путей (design.md change
/// `show-embedded-exec-output`, D4, D5; `unify-host-paths` D7). Если бы
/// launcher вычислял их второй раз, `cwd`, проверенный сервером, мог бы
/// разойтись с тем, что запускает раннер. Значения берутся один раз здесь и
/// передаются обоим.
///
/// Для чего: composition root (`CodeLabEmbeddedAgentModule`) получает готовые
/// [opener] с `execThroughClient: true` (D3, D8) и [launcher], который
/// `EmbeddedTransportResolver` превращает в раннер терминалов. Импорт
/// `codelab_embedded/io.dart` разрешён только composition root (`AGENTS.md`
/// §5).
///
/// Как использовать: один экземпляр на scope, `environment` — окружение
/// процесса (`Platform.environment`) или шов теста, [logger] — логгер проекта
/// для агента и для события `exec.tree_walk_failed` при остановке дерева.
final class EmbeddedHostWiring {
  EmbeddedHostWiring({
    required Map<String, String> environment,
    required Logger logger,
    LocalOpenerFactory openerFactory = localEmbeddedAgentOpener,
  }) : opener = openerFactory(
         environment: environment,
         logger: logger,
         execThroughClient: true,
       ),
       launcher = hostProcessLauncher(environment: environment, logger: logger);

  /// Открыватель агента; команды `exec` идут через терминал клиента.
  final EmbeddedAgentOpener opener;

  /// Запуск процессов хоста для `terminal/create` встроенного агента.
  final EmbeddedProcessLauncher launcher;
}
