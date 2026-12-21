/// Основной барель моста `codelab_setup`: настройка Dart-агента для клиентов
/// (`dart-agent-and-clients` §12.4.2; design.md changes
/// `add-agent-configuration`, D14, OQ2 (а), и `add-provider-setup-ui`, D2, D5,
/// D6, D7, D8, D9, D10, D11, D26).
///
/// Почему: клиенты (`apps/*`) не импортируют `package:codelab_agent_*`
/// напрямую (`AGENTS.md` §5), а типы конфигурации, доступ к настройкам, снимок
/// и запись конфига, проверка `/models` и удаление провайдера нужны и app, и
/// CLI. Мост реэкспортирует чистые типы ядра, как `codelab_embedded`
/// реэкспортирует `ProviderConfig`, и держит общую логику в одном месте
/// (SETUP-8).
///
/// Для чего: барель остаётся web-безопасным — ни `dart:io`, ни
/// `package:codelab_agent_io/`, ни `package:http/io_client.dart`, ни ссылок на
/// `io.dart` (правило сторожа, `melos run guard`; `melos run web-compile`
/// собирает его в JS и Wasm). Всё, что требует `dart:io`, живёт в `io.dart`.
///
/// Как использовать: `import 'package:codelab_setup/codelab_setup.dart';`.
/// - `resolveSettingsAccess(...)` — чьи настройки и какие цели записи (D5);
/// - порт `AgentConfigStore`, `AgentConfigSnapshot` и исходы `ConfigSaveOutcome`;
///   файловая реализация — `FileAgentConfigStore` в `io.dart`;
/// - модели представления: `providerEntriesOf` строит `ProviderEntryView` со
///   статусом ключа `KeyStatusView` и источником `ConfigSourceView` без чтения
///   значений;
/// - `settingFieldsOf` строит `SettingFieldView` — строки `/settings`
///   (`key value source`, источники `default|user|project|local|config|env`)
///   по реестру `SettingsRegistry` ядра; значения карт и секретов не
///   раскрываются;
/// - `ProviderCheck`/`HttpProviderCheck` — проверка `/models`; IO-фабрика —
///   `ioProviderCheck()` в `io.dart`;
/// - `ProviderRemover` — удаление провайдера одним `apply` и секрета после
///   `ConfigSaved` (SETUP-24);
/// - `SecretValue` — значение секрета, которое не печатается (SETUP-1);
/// - мастер провайдера (D2, D7, D9, D26): `ProviderSetupFlow` — автомат,
///   который строит composition root с портами `ProviderCheck`, `ProviderKeys`
///   и `ProviderSetupCommitter` («секрет → конфиг», откат созданного секрета);
///   пресеты — `ProviderPresets.all`, итог — `ProviderSetupPlan.toEdits()`;
/// - готовность: `providerSetupNeeded(snapshot)` — «нет провайдера» по
///   типизированным проблемам загрузчика, `checkProviderReadiness` — модель и
///   ключ готовы к ходу;
/// - MCP-серверы (D11): `McpServerDraft` — форма, `mcpServerEntriesOf` —
///   строки страницы; запись — `McpServerCommitter` (`commit`, `setEnabled`,
///   `disableHere`), удаление — `McpServerRemover` (`remove`, `enableHere`);
///   `AgentConfigSnapshot.rejections` — проблемы, из-за которых агент отклонит
///   конфиг (Q30);
/// - `sessionDefaultsOf(snapshot, access)` → `SessionDefaultsView` — режим и
///   effort новых сессий, источники, сужение проектом, цель записи (change
///   `add-settings-agents-modes`, D6);
/// - `restartRequiredServers(before, after)` и `restartRequiredProviders` —
///   что агент отложит до перезапуска (Q31, Q35); правило одно, в
///   `planConfigReload` ядра, мост лишь называет имена;
/// - страница навыков (`add-app-skills-page`, D4): `agentExtensionsOf(snapshot,
///   extensions, userHome:)` строит `AgentExtensionsView` — цепочку
///   `AGENTS.md`, навыки и шаблоны без текстов файлов (SETUP-25); файлы читает
///   `readAgentExtensions` в `io.dart`.
///
library;

// Стиль путей хоста (change `unify-client-host-paths`, D5).
//
// Почему: клиентам нельзя импортировать `package:codelab_agent_*`
// (`AGENTS.md` §5), а `skillsListEdit` по стилю решает, относителен ли корень
// навыков (`C:\skills` на Windows), то есть выдавать ли согласие недоверенному
// проекту. Тип чистый и web-безопасный.
//
// Как использовать: значение выбирает хост (`localHostPaths` из `io.dart`) один
// раз в composition root и передаёт вниз; application-слой ОС не читает.
export 'package:codelab_agent_core/codelab_agent_core.dart' show HostPaths;

export 'package:codelab_agent_core/codelab_agent_core.dart'
    show
        CancelToken,
        CancelTokenSource,
        ConfigConflictException,
        ConfigEdit,
        ConfigIssue,
        ConfigIssueKind,
        ConfigLayer,
        ConfigLoadResult,
        ConfigSnapshot,
        ConfigTarget,
        ConfigValueException,
        DiagnosticLevel,
        ExtensionDiagnostic,
        ExtensionScope,
        RemoveMcpServer,
        RemoveTable,
        SecretBackendInfo,
        SecretNames,
        SetValue,
        SettingDescriptor,
        SettingScope,
        SettingType,
        SettingsRegistry,
        UnsetValue,
        UpsertMcpServer,
        before1Note,
        isValidMcpServerName;

export 'src/access/settings_access.dart';
export 'src/config/agent_config_store.dart';
export 'src/config/config_source_view.dart';
export 'src/config/display_base_url.dart';
export 'src/extensions/agent_extensions_of.dart';
export 'src/extensions/agent_extensions_view.dart';
export 'src/extensions/skills_list_edit.dart';
export 'src/mcp/mcp_restart.dart';
export 'src/mcp/mcp_server_committer.dart';
export 'src/mcp/mcp_server_draft.dart';
export 'src/mcp/mcp_server_remover.dart';
export 'src/mcp/mcp_transport_kind.dart';
export 'src/provider/http_provider_check.dart';
export 'src/provider/provider_check.dart';
export 'src/provider/provider_keys.dart';
export 'src/provider/provider_presets.dart';
export 'src/provider/provider_readiness.dart';
export 'src/provider/provider_remover.dart';
export 'src/provider/provider_setup_committer.dart';
export 'src/provider/provider_setup_flow.dart';
export 'src/provider/provider_setup_plan.dart';
export 'src/secret/secret_value.dart';
export 'src/views/agent_definition_row_view.dart'
    show
        AgentDefinitionRowView,
        AgentRowScope,
        AgentRowStatus,
        agentDefinitionRowsOf;
export 'src/views/key_status_view.dart';
export 'src/views/mcp_server_entry_view.dart';
export 'src/views/provider_entry_view.dart'
    show ProviderEntryView, providerEntriesOf;
export 'src/views/session_defaults_view.dart';
export 'src/views/setting_edit_rules.dart';
export 'src/views/setting_field_view.dart';
