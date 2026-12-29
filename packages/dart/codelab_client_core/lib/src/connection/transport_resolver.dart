import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';

import '../workspace/client_workspace_exception.dart';
import 'connection_profile.dart';
import 'secret_source.dart';

/// Превращает [ConnectionProfile] в транспорт ACP.
///
/// Почему: kit — чистый Dart и не открывает процессы и сокеты сам; как
/// получить транспорт, решает платформа хоста (spec acp-client-kit «Профили
/// и резолверы транспорта»).
///
/// Для чего: `ClientWorkspace` выбирает первый резолвер, у которого
/// [supports] вернул `true`, и вызывает [open] при подключении и при каждом
/// переподключении.
///
/// Как использовать: composition root регистрирует резолверы в
/// `ClientWorkspace(resolvers: ...)`. [open] может бросить исключение — оно
/// становится `ConnectionFailed` и уходит вызывающему `connect`.
///
/// Параметр `projectDirectory` метода [open] — **корень процесса агента**
/// (`WorkspaceState.agentDirectory`, D11/D15 change `require-project-folder`):
/// папка триггера, которым агент стартовал, а не обязательно выбранный проект.
/// Имя параметра сохранено ради совместимости публичного API kit и CLI; у
/// `connect` корень процесса совпадает с папкой проекта.
abstract interface class TransportResolver {
  bool supports(ConnectionProfile profile);

  Future<AcpTransport> open(
    ConnectionProfile profile, {
    required String projectDirectory,
  });
}

/// Необязательная способность [TransportResolver]: отдать раннер терминалов
/// профиля.
///
/// Почему: встроенный агент должен исполнять `terminal/create` раннером моста
/// (правила `LocalExecutionEnv`, ENV-6), а не раннером приложения с окружением
/// приложения; kit раннеров не создаёт и платформы не знает (D6 change
/// `show-embedded-exec-output`, spec `acp-client-kit` «Раннер терминалов
/// профиля»).
///
/// Для чего: `ClientWorkspace` проверяет резолвер через `is` (обязательный
/// член сломал бы существующих реализаторов) и передаёт раннер в
/// `connect`/`reconnect` бэкенда. Правило профиля [EmbeddedProfile]: раннер
/// от источника либо `terminal: false`; раннер приложения встроенному агенту
/// не подставляется ни при `null`, ни при резолвере без этого интерфейса.
/// Для внешних профилей `null` — раннер приложения, как раньше.
///
/// Как использовать: резолвер встроенного агента реализует интерфейс и
/// возвращает `IoTerminalProcessRunner(start: …)` поверх запуска моста.
abstract interface class TerminalRunnerSource {
  /// Раннер терминалов для соединения [profile] или `null`.
  ///
  /// Контракт `null`: у профиля нет своего раннера. Для [EmbeddedProfile] это
  /// `NoTerminalRunner` (`terminal: false`, встроенный агент исполняет команды
  /// сам); для остальных профилей — раннер приложения. Вызывается на каждый
  /// `connect` и `reconnect`; исключение превращается в ошибку подключения
  /// (публикуется как `ConnectionView.failed`). Раннер живёт ровно поколение
  /// соединения (D6 change `show-embedded-exec-output`).
  TerminalProcessRunner? terminalRunnerFor(ConnectionProfile profile);
}

/// Фабрика stdio-транспорта по его конфигурации.
typedef StdioTransportFactory =
    AcpTransport Function(StdioAcpTransportConfig config);

/// Фабрика WebSocket-транспорта по его конфигурации.
typedef WebSocketTransportFactory =
    AcpTransport Function(WebSocketAcpTransportConfig config);

/// [TransportResolver] поверх фабрик конфигураций `codelab_acp_transports`.
///
/// Почему: перевод профиля в `StdioAcpTransportConfig` или
/// `WebSocketAcpTransportConfig` одинаков для всех хостов, а различаются
/// только фабрики: настоящие IO-транспорты в приложении и CLI, фейковые в
/// тестах (design D8).
///
/// Для чего: единственное место, где [StdioProfile.runInProjectDirectory]
/// превращается в `cwd` процесса, а ссылка [WebSocketProfile.tokenRef] — в
/// значение токена из [secrets].
///
/// Как использовать: `ConfigTransportResolver(stdio: StdioAcpTransport.new,
/// webSocket: WebSocketAcpTransport.new, secrets: ...)`; вид профиля без
/// фабрики не поддерживается.
final class ConfigTransportResolver implements TransportResolver {
  const ConfigTransportResolver({this.stdio, this.webSocket, this.secrets});

  final StdioTransportFactory? stdio;
  final WebSocketTransportFactory? webSocket;
  final SecretSource? secrets;

  @override
  bool supports(ConnectionProfile profile) => switch (profile) {
    StdioProfile() => stdio != null,
    WebSocketProfile() => webSocket != null,
    // Встроенный агент собирает хост своим резолвером (D7): здесь нет ни
    // процесса, ни сокета, а ядра агента kit не знает.
    EmbeddedProfile() => false,
  };

  @override
  Future<AcpTransport> open(
    ConnectionProfile profile, {
    required String projectDirectory,
  }) async {
    switch (profile) {
      case StdioProfile(:final command, :final args, :final env):
        if (profile.isRemote && profile.runInProjectDirectory) {
          throw const ClientWorkspaceException(
            'Remote profiles cannot set the local process directory.',
          );
        }
        final factory = stdio;
        if (factory == null) {
          throw UnsupportedConnectionProfileException(profile);
        }
        return factory(
          StdioAcpTransportConfig(
            command: command,
            args: args,
            env: env,
            cwd: profile.runInProjectDirectory ? projectDirectory : null,
          ),
        );
      case WebSocketProfile(:final uri, :final tokenRef):
        final factory = webSocket;
        if (factory == null) {
          throw UnsupportedConnectionProfileException(profile);
        }
        final token = tokenRef == null ? null : await secrets?.read(tokenRef);
        return factory(WebSocketAcpTransportConfig(uri: uri, token: token));
      case EmbeddedProfile():
        throw UnsupportedConnectionProfileException(profile);
    }
  }
}
