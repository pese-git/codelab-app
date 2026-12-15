import 'dart:math';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:http/http.dart' as web;

/// Конфигурация встроенного агента: результат загрузчика конфигурации и
/// профиль хоста (design.md change `add-embedded-agent-mode`, D2).
///
/// Почему не `ProviderConfig`: конфиг 8.5 — это `CoreConfig` с несколькими
/// провайдерами и маршрутизацией; свой тип продублировал бы схему.
///
/// Как использовать: открыватель хоста берёт [core] и [host] из
/// `ConfigLoadResult` и передаёт вместе с [hostProfile] в
/// `createEmbeddedAgent`. [hostPaths] — стиль путей хоста для сервера ACP
/// (`AcpServerConfig.hostPaths`): настольные открыватели кладут сюда тот же
/// экземпляр `localHostPaths`, что и в базовое окружение и фабрику `localEnv`
/// (design.md change `unify-host-paths`, D7 «Один стиль на хост»).
///
/// [execThroughClient] включает вывод команд встроенного агента в терминале
/// клиента (design.md change `show-embedded-exec-output`, D3).
final class EmbeddedAgentConfig {
  const EmbeddedAgentConfig({
    required this.hostProfile,
    required this.core,
    required this.host,
    this.hostPaths = HostPaths.posix,
    this.execThroughClient = false,
  });

  /// `embedded-app-desktop` или `embedded-cli` (`mobile` и `web` — этап 10).
  final String hostProfile;

  /// Провайдеры, модель по умолчанию, MCP, `permissions.mode` и прочее.
  final CoreConfig core;

  /// `secretsBackend`, `sessionsDir`, `fsync` и сужение профилей.
  final HostSettings host;

  /// Правила перевода путей хоста и ядра для сервера ACP. По умолчанию POSIX:
  /// основной барель web-безопасен и ОС не угадывает (PKG-6); Windows задаёт
  /// только настольный открыватель.
  final HostPaths hostPaths;

  /// Исполнять `exec` и фон через `terminal/*` клиента, файлы — локально.
  ///
  /// Почему флаг, а не всегда: корректность зависит от клиентской половины
  /// (раннер терминалов моста с окружением по ENV-6): если клиент объявит
  /// `terminal` с раннером, наследующим окружение приложения, путь станет
  /// небезопасным. Включение — согласованное решение composition root,
  /// который проводит обе половины (D3). По умолчанию `false`: фикстуры и
  /// сценарии прежние.
  ///
  /// Для чего: `assembleEmbeddedAgent` передаёт значение в
  /// `AcpServerConfig.shellThroughClient` профилей `embedded-*`.
  final bool execThroughClient;
}

/// Ресурсы хоста встроенного агента; создаёт `io.dart` (настольные хосты) или
/// тест (design.md change `add-embedded-agent-mode`, D2).
///
/// Почему отдельный объект: пакет не создаёт `http.Client`, `Clock`, `Random`
/// и `IdGenerator` сам (PKG-6) и не знает, где лежат файлы и журнал.
///
/// Как использовать: поля передаются в `AgentCoreServices` как есть.
/// [localEnv] — фабрика env сессии по её `cwd`; сервер вызывает её с `/` при
/// создании, поэтому она должна быть чистой и дешёвой (без обращения к ФС).
/// Containment по `cwd` даёт `BoundedEnv` ядра (ENV-2), фабрика его не строит.
final class EmbeddedHostServices {
  const EmbeddedHostServices({
    required this.baseEnv,
    required this.localEnv,
    required this.sessions,
    required this.secrets,
    required this.http,
    required this.logger,
    required this.clock,
    required this.ids,
    required this.random,
    required this.platform,
    this.closeHttpOnDispose = false,
    this.mcp,
    this.projectFiles,
    this.skillFiles,
    this.hostFiles,
    this.agentConfigPaths,
    this.lastModel,
    this.configSource,
    this.projectConfig,
    this.closeConfigSource,
    this.usageLedger,
    this.processProbe,
    this.logProviderErrorBodies = false,
  });

  /// Режим диагностики ошибок провайдера (design.md change
  /// `log-provider-error-body`, D3, D11): `true` — сервисы LLM каждого снимка
  /// конфигурации получают `CoreLlmServices.logProviderErrorBodies`, и вслед
  /// за `llm.provider_error` пишется `llm.provider_error.body` с телом
  /// ответа после маскирования. Выключен по умолчанию; настольный открыватель
  /// включает его по параметру `debugLlmErrors` или `CODELAB_DEBUG_LLM_ERRORS=1`
  /// и сам пишет `llm.provider_error.body_enabled`. Основной барель окружения
  /// не читает (web-безопасность).
  final bool logProviderErrorBodies;

  /// Локальный env хоста: базовое окружение инструментов ядра.
  final ExecutionEnv baseEnv;

  /// Env сессии для `AcpServerConfig.localEnv` (профили `embedded-*`, D4).
  /// Для других профилей (только `testing.dart`) используется как локальный
  /// листинг, а файлы и команды идут через клиента, как у бинаря по stdio.
  final ExecutionEnv Function(String cwd) localEnv;

  final SessionStore sessions;

  /// Файл `usage.json` рядом с журналом сессии (change `add-usage-ledger`, D3,
  /// D13): настольный открыватель передаёт `JsonlUsageLedgerStore` над тем же
  /// хранилищем журналов. `null` — у основного барела (web), сценарного
  /// открывателя и тестов: отчёт `/usage` строится в памяти. Тип из ядра:
  /// основной барель остаётся web-безопасным.
  final UsageLedgerStore? usageLedger;

  /// Проба процессов ОС для фоновых задач (change `add-background-jobs`,
  /// D13.1): настольный открыватель передаёт `LocalProcessProbe()`; по ней
  /// `JobManager` пишет `host` и время старта процесса в запись `job`, а
  /// восстановление опознаёт и завершает сирот. `null` — у основного барела
  /// (web) и сценарного открывателя без `localProcessProbe`: процессы не
  /// проверяются. Тип из ядра: основной барель остаётся web-безопасным.
  final ProcessProbe? processProbe;

  final SecretResolver secrets;

  /// HTTP-клиент провайдеров и MCP.
  final web.Client http;

  /// Закрывать [http] в `dispose`: `true`, если клиент создан хостом.
  final bool closeHttpOnDispose;

  final Logger logger;
  final Clock clock;
  final IdGenerator ids;

  /// Случайность для джиттера повторов провайдеров (PKG-6).
  final Random random;

  /// Платформа для системного промпта (`Platform.operatingSystem`).
  final String platform;

  final McpConnector? mcp;
  final ProjectFilesSource? projectFiles;

  /// Порт файлов навыков (design.md change `add-agent-skills`, D1, D19).
  /// Открыватели кладут тот же `ProjectFilesLoader`, что в [projectFiles];
  /// `null` — навыков нет (web, тесты). Тип из ядра: основной барель остаётся
  /// web-безопасным.
  final SkillFilesSource? skillFiles;

  /// Файловая система процесса агента для корней только для чтения (каталоги
  /// навыков вне рабочей папки; D5, D17, D19). `null` — корней нет.
  /// `execOnHost` не нужен: `AcpAgentServer` ставит его сам при `localEnv`.
  final ExecutionEnv? hostFiles;

  /// Пути конфигурации агента для PERM-11 (design.md change
  /// `add-config-writer-and-reload`, D8): открыватель настольных хостов
  /// строит их `agentConfigPathsFor` из тех же входов, что загрузка конфига.
  /// `null` — у сценарных открывателей `$CODELAB_HOME` не читается, защищает
  /// только список §7.6.1.
  final AgentConfigPaths? agentConfigPaths;

  /// Память последней явно выбранной модели (design.md change
  /// `optional-default-model`, D6, D8): настольный открыватель передаёт
  /// файловую реализацию над `$CODELAB_HOME`. `null` — у сценарного
  /// открывателя и web-хоста: сценарий детерминирован, а `dart:io` в
  /// основном барели недоступен.
  final LastModelStore? lastModel;

  /// Источник перезагрузки конфига (change `add-config-writer-and-reload`,
  /// D7, D13): открыватель настольных хостов создаёт `FileConfigSource` после
  /// успешной загрузки. Если задан, `createEmbeddedAgent` строит `modelsFor`
  /// над конфигом, а ядро получает источник в `AgentCoreServices.config`.
  /// `null` — у сценарных открывателей перезагрузки нет.
  final ConfigSource? configSource;

  /// Порт конфигурации папки сессии (change `require-project-folder`, D21,
  /// Q18): настольный открыватель передаёт тот же `FileConfigSource`.
  ///
  /// Что берётся от папки запуска, а что от сессии: от папки запуска — процесс
  /// (секреты и их бэкенд, журналы, HTTP-клиент, профиль, `trusted_projects`,
  /// наблюдатель за конфигом и перезагрузка); от папки сессии — всё, что входит
  /// в `CoreConfig`: провайдеры и каталог моделей, разрешения, бюджет,
  /// MCP-серверы конфигурации. Модель сессии строится `modelsFor` на общих
  /// HTTP-клиенте и резолвере секретов. `null` — у сценарного открывателя:
  /// сессия вне корня получает `withoutProject`. Если задан,
  /// `createEmbeddedAgent` строит `modelsFor` даже без [configSource].
  final ProjectConfigLoader? projectConfig;

  /// Закрытие [configSource] (наблюдатели, таймеры). Источник — класс
  /// `dart:io`, поэтому web-безопасный пакет знает только эту функцию; её
  /// зовёт `EmbeddedAgent.dispose()` отдельным шагом `config_source` после
  /// `runtime.dispose()`. Должна быть идемпотентной.
  final Future<void> Function()? closeConfigSource;
}

/// Невалидная конфигурация встроенного агента: проблемы загрузчика без
/// значений секретов (CFG-2; design.md change `add-embedded-agent-mode`, D5).
///
/// Как использовать: открыватель хоста бросает её до создания ресурсов
/// (`io.dart`) и передаёт [issues] загрузчика и каталог состояния
/// [home] (`codelabHomeOf`). CLI печатает [message] в stderr с кодом `64`, app
/// показывает его в баннере соединения. Текст — строки
/// `<location>: [<key>: ]<message>` формы `config check` и последней строкой
/// подсказка; значений ключей в нём нет, потому что [ConfigIssue] их не хранит.
final class EmbeddedAgentConfigException implements Exception {
  EmbeddedAgentConfigException(this.issues, {required String home})
    : message = [
        for (final issue in issues) '$issue',
        'Configure the embedded agent in $home/config.yaml; '
            'check it with: codelab config check',
      ].join('\n');

  final List<ConfigIssue> issues;

  /// Готовый текст для stderr и баннера.
  final String message;

  @override
  String toString() => 'EmbeddedAgentConfigException: $message';
}
