import 'config_issue.dart';
import 'core_config.dart';
import 'host_settings.dart';

/// Результат `CoreConfig.fromLayers` (§17.5.2).
///
/// Почему отдельно от `config_issue.dart`: проблему конфигурации описывают
/// все шаги проверки, а результат ссылается на готовый `CoreConfig`; в одном
/// файле каждый шаг проверки зависел бы от итоговой конфигурации.
///
/// Инвариант: [config] и [host] равны `null` тогда и только тогда, когда
/// [issues] не пусто. [warnings] не мешают запуску.
final class ConfigLoadResult {
  const ConfigLoadResult({
    this.config,
    this.host,
    this.issues = const [],
    this.warnings = const [],
    this.sources = const [],
    this.values = const {},
  });

  final CoreConfig? config;

  /// Ключи, которые читает хост, а не ядро.
  final HostSettings? host;
  final List<ConfigIssue> issues;
  final List<ConfigIssue> warnings;

  /// Источники слоёв по порядку.
  final List<String> sources;

  /// Плоская карта листьев итогового дерева после слияния (design.md change
  /// `add-config-writer-and-reload`, D8, «ConfigLoadResult.values»).
  ///
  /// Почему: перезагрузка сравнивает прежний и новый снимок по ключам, а у
  /// `CoreConfig` и `HostSettings` общего вида листьев нет. Карта — основа
  /// списка `changedKeys` и решения об отложенных ключах.
  ///
  /// Что внутри: путь ключа (формат [KeyPath], как у `SettingsRegistry`) →
  /// значение листа «как в файлах», без раскрытия `${…}`. Список — один лист
  /// (`permissions.deny`); отображение раскрыто до листьев; элемент
  /// `mcp.servers` лежит целиком под `mcp.servers[<имя>]`, и только у
  /// включённого сервера (выключенного нет и в `CoreConfig`). Пусто при
  /// проблемах загрузки. В лог и отчёты попадают только ключи.
  final Map<String, Object?> values;

  /// Конфиг или исключение: так делает хост, которому ошибка конфигурации —
  /// отказ при старте (`serve`, код `64`). При проблеме вида
  /// `ConfigIssueKind.inlineSecret` (писатель, предконфигурация; файл конфига
  /// её больше не даёт, R8-4) бросается [ConfigInlineSecretException]
  /// (§17.5.2).
  CoreConfig orThrow() {
    final config = this.config;
    if (config != null && issues.isEmpty) {
      return config;
    }
    for (final issue in issues) {
      if (issue.kind == ConfigIssueKind.inlineSecret) {
        throw ConfigInlineSecretException(issues, issue.key);
      }
    }
    throw ConfigException(issues);
  }
}
