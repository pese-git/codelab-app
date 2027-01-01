/// Embeddable pure Dart CodeLab agent core.
///
/// Web-safe by construction: no `dart:io`, `dart:isolate`, `dart:ffi` or
/// Flutter imports (invariant PKG-1, checked by `melos run guard`).
library;

export 'src/agents/agent_definition.dart';
export 'src/cancel/cancel_token.dart';
export 'src/commands/arguments.dart' show splitArguments, substituteArguments;
export 'src/commands/command_template.dart'
    show
        CommandTemplate,
        TemplateParseResult,
        availableCommands,
        parseCommandTemplates,
        reservedCommandNames;
export 'src/commands/expand_command.dart';
export 'src/commands/slash_command.dart';
export 'src/config/config_edit.dart';
export 'src/config/config_issue.dart';
export 'src/config/config_load_result.dart';
export 'src/config/config_reload_plan.dart'
    show ConfigReloadPlan, planConfigReload;
export 'src/config/config_source.dart';
export 'src/config/config_tree.dart';
export 'src/config/core_config.dart';
export 'src/config/host_settings.dart';
export 'src/config/project_config.dart';
// Привязка ссылок проектного провайдера и HTTP-сервера MCP к адресу (D23;
// change `bind-mcp-secrets-to-origin`, D3): мигратор `codelab_agent_io`
// проверяет по ней, можно ли перенести ссылку из закоммиченного `config.yaml`
// в `config.local.yaml` (D26, C5.6, D7). Остальное в файле — внутренности
// загрузки.
export 'src/config/provider_binding.dart'
    show
        ProviderKeyBinding,
        ProviderReference,
        ProviderReferenceKind,
        mcpServerOrigin,
        mcpServerReferences,
        providerOrigin,
        providerReferences,
        referencesIn;
export 'src/config/secret_references.dart';
export 'src/config/inline_secrets.dart'
    show
        InlineSecretFinding,
        InlineSecretKind,
        findInlineSecrets,
        hasInlineSecret,
        literalSecretTag;
export 'src/config/key_path.dart'
    show KeyPath, KeyPathSegment, nearestKey, samePath, splitKeyPath;
export 'src/config/mask_url.dart'
    show
        displaySafeConfigValue,
        hidesConfigLiteral,
        maskMcpArgs,
        maskUrl,
        opaqueMask,
        redactedMask;
export 'src/config/redact_settings.dart';
export 'src/config/secret_name_rule.dart';
export 'src/config/settings_registry.dart' hide coveringDescriptors;
export 'src/env/background_shell.dart';
export 'src/env/process_probe.dart';
export 'src/env/bounded_env.dart' show BoundedEnv;
export 'src/env/execution_env.dart';
export 'src/env/host_paths.dart';
export 'src/env/listing_overlay_env.dart';
export 'src/env/memory_env.dart'
    show MemoryExecutionEnv, decodeUtf8Strict, sliceLines;
export 'src/host/build_agent_core.dart';
export 'src/host/host_profile.dart';
export 'src/host/last_model_store.dart';
export 'src/host/services.dart';
export 'src/llm/decorators/fallback.dart';
export 'src/llm/decorators/retry.dart' show RetryPolicy, withTransientRetry;
export 'src/llm/decorators/watchdog.dart';
// Фоновые задачи сессии (change `add-background-jobs`, D4). Приёмник вывода
// `JobOutputSink` внутренний и не экспортируется.
export 'src/jobs/job_manager.dart' show JobManager;
export 'src/jobs/job_output_sink.dart' show JobOutputSlice;
export 'src/jobs/job_types.dart';
export 'src/jobs/terminal_mirror.dart' show terminalGapNote;
export 'src/jobs/session_background_jobs.dart' show SessionBackgroundJobs;
export 'src/jobs/jobs_config.dart' show JobsConfig;
export 'src/llm/builtin_models.dart'
    show builtinModelInfo, safeDefaultContextWindow;
export 'src/llm/errors.dart';
export 'src/llm/event_stream.dart';
export 'src/llm/events.dart';
export 'src/llm/messages.dart';
export 'src/llm/model_catalog.dart';
export 'src/llm/model_ref.dart';
export 'src/llm/overflow.dart' show isContextOverflow;
export 'src/llm/provider_config.dart';
export 'src/llm/provider_factory.dart';
// Декодер SSE нужен транспортам других пакетов (MCP streamable HTTP): второй
// реализации нет (§2.6, change `add-agent-mcp-client`, D10).
export 'src/llm/sse.dart' show ServerSentEvent, SseDecoder;
export 'src/llm/stream_function.dart';
export 'src/llm/usage.dart';
export 'src/loop/agent_events.dart';
export 'src/loop/loop_config.dart'
    show
        AfterToolCallHook,
        BeforeToolCallHook,
        Block,
        ResultOverride,
        StepResult,
        StepUpdate;
export 'src/loop/turn_budget.dart';
export 'src/mcp/mcp_connector.dart';
export 'src/mcp/mcp_server_config.dart';
export 'src/mcp/mcp_server_name.dart';
export 'src/mcp/mcp_status_port.dart';
export 'src/mcp/mcp_tool_name.dart';
export 'src/mcp/mcp_transport.dart';
export 'src/permissions/agent_config_paths.dart' show AgentConfigPaths;
export 'src/permissions/gate.dart';
export 'src/permissions/modes.dart';
export 'src/permissions/pattern.dart';
export 'src/permissions/policy.dart' show PolicyRules;
export 'src/project/project_context.dart';
export 'src/project/project_extensions.dart';
export 'src/project/project_files.dart';
export 'src/skills/skill_catalog.dart';
export 'src/skills/skill_files.dart';
export 'src/skills/skill_root_entry.dart';
export 'src/usage/usage_ledger.dart';
export 'src/usage/usage_ledger_report.dart';
export 'src/usage/usage_ledger_store.dart';
export 'src/subagents/subagent_model.dart'
    show
        SubagentCallRef,
        SubagentFailure,
        SubagentId,
        SubagentReport,
        SubagentRequestRef,
        SubagentSnapshot,
        SubagentState,
        SubagentWait,
        SubagentsInfo;
export 'src/subagents/subagent_types.dart' show builtinSubagentTypes;
export 'src/subagents/subagents_config.dart' show SubagentsConfig;
export 'src/skills/skills_config.dart';
export 'src/runtime/agent_runtime.dart'
    show AgentRuntime, SessionCwdNotAdmitted;
export 'src/runtime/agent_session.dart';
export 'src/runtime/config_reload.dart';
export 'src/runtime/core_agent_info.dart' show coreAgentVersion;
export 'src/runtime/session_actions.dart';
export 'src/runtime/select_session_model.dart';
export 'src/secrets/before_1_note.dart';
export 'src/secrets/memory_secret_store.dart';
export 'src/secrets/secret_lookup.dart';
export 'src/secrets/secret_names.dart';
export 'src/secrets/secret_resolver.dart';
export 'src/secrets/secret_store.dart';
export 'src/secrets/secret_template.dart';
export 'src/session/ids.dart' show isSessionIdFormat;
export 'src/session/memory_session_store.dart';
export 'src/session/parse.dart';
export 'src/session/records.dart';
export 'src/subagents/subagent_report.dart' show failureWire;
export 'src/session/session_store.dart';
export 'src/session/slug.dart';
export 'src/session/summary.dart';
export 'src/tools/agent_tool.dart';
export 'src/tools/tasks/task_list.dart';
export 'src/tools/schema_shape.dart' show schemaKeywordViolations;
export 'src/util/canonical_json.dart' show canonicalJson;
export 'src/util/clock.dart'
    show Clock, ClockTimer, SystemClock, delayCancellable;
export 'src/util/ids.dart';
export 'src/util/logger.dart';
export 'src/util/posix_path.dart' show isInside, normalizePath;
export 'src/util/result.dart';

const codelabAgentCorePackageName = 'codelab_agent_core';
