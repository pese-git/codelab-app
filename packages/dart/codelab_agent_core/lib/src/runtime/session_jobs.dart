import '../env/background_shell.dart';
import '../env/execution_env.dart';
import '../host/host_profile.dart';
import '../host/services.dart';
import '../jobs/job_manager.dart';
import '../jobs/jobs_config.dart';
import '../loop/agent_events.dart';
import '../tools/builtin/exec.dart';
import '../tools/builtin/job_kill.dart';
import '../tools/builtin/job_output.dart';
import '../tools/registry.dart';
import '../util/logger.dart';

/// Включает фоновые команды корневой сессии: создаёт её [JobManager] и ставит
/// в [registry] `exec` с фоном, `job_output` и `job_kill`. `null` — фона нет.
///
/// Почему: решение принимается один раз при открытии корневой сессии по снимку
/// конфигурации [config] (change `add-background-jobs`, D3, D12); схема `exec`
/// и менеджер берут лимиты из него, поэтому `reloadConfig` открытую сессию не
/// меняет.
///
/// Для чего: единственное место, где сходятся профиль, окружение и реестр
/// фоновых команд. `exec` заменяется и без фона, если у сессии есть
/// [readOnlyRoots] навыков: их пути он должен знать.
///
/// Как использовать: зовёт `RootSessionBuilder.build` после инструментов
/// навыков и до `agent` — порядок схем входит в кэш промпта. Дочерние сессии
/// идут другим путём (`ChildSessionBuilder`) и фона не получают (JOB-10).
/// [emit] зовётся только при запуске и завершении задач, когда сессия уже есть.
JobManager? registerSessionJobs(
  ToolRegistry registry, {
  required HostProfile profile,
  required AgentCoreServices services,
  required JobsConfig config,
  required ExecutionEnv env,
  required List<String> readOnlyRoots,
  required bool execOnHost,
  required SessionId sessionId,
  required Logger logger,
  required Future<void> Function(AgentEvent event) emit,
}) {
  final backgroundOff = _backgroundOffReason(
    jobsConfig: config,
    env: env,
    registry: registry,
  );
  final jobsOn =
      profile.isOn(HostCapability.backgroundJobs) &&
      profile.isOn(HostCapability.shellExec) &&
      backgroundOff == null;
  if (profile.isOn(HostCapability.backgroundJobs) &&
      profile.isOn(HostCapability.shellExec) &&
      backgroundOff != null) {
    logger.log(
      LogLevel.info,
      'job.session_off',
      fields: {'session_id': sessionId.value, 'reason': backgroundOff},
    );
  }
  final jobs = jobsOn
      ? JobManager(
          clock: services.clock,
          ids: services.ids,
          logger: BoundLogger(logger, {'session_id': sessionId.value}),
          maxRunning: config.maxRunning,
          bufferBytes: config.bufferBytes,
          pollInterval: config.pollInterval,
          // Журнал задач (D13.3): ожидаемый вызов через очередь агента, как у
          // субагентов.
          sessionId: sessionId,
          probe: services.processProbe,
          emit: emit,
        )
      : null;
  if ((readOnlyRoots.isNotEmpty || jobsOn) &&
      registry.lookup('exec') is ExecTool) {
    registry.register(
      ExecTool(
        readOnlyRoots: readOnlyRoots,
        execInReadOnlyRoots: execOnHost,
        backgroundEnabled: jobsOn,
        backgroundMaxDuration: config.maxDuration,
      ),
    );
  }
  if (jobsOn) {
    registry
      ..register(JobOutputTool())
      ..register(JobKillTool());
  }
  return jobs;
}

/// Причина, по которой корневая сессия остаётся без фона, или `null`, если
/// он включён (design.md change `add-background-jobs`, D3, D12, Q9).
///
/// Порядок проверок: `jobs.enabled`, env без `BackgroundShell`, `exec`
/// реестра не встроенный (хост подменил инструмент — схему и поведение
/// хоста не меняем).
String? _backgroundOffReason({
  required JobsConfig jobsConfig,
  required ExecutionEnv env,
  required ToolRegistry registry,
}) {
  if (!jobsConfig.enabled) {
    return 'config_disabled';
  }
  if (env is! BackgroundShell) {
    return 'env_unsupported';
  }
  if (registry.lookup('exec') is! ExecTool) {
    return 'exec_replaced';
  }
  return null;
}
