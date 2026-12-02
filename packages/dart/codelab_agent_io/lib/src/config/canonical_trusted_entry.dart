/// Канонизация одного элемента `trusted_projects` (design.md change
/// `unify-host-paths`, D6 «Доверие: порядок перевода»).
///
/// ЗАГЛУШКА красных тестов (задача 4.1): поведение намеренно неверно — функция
/// возвращает элемент как есть и не выполняет шагов D6. Настоящая реализация —
/// задача 4.2.
///
/// Почему отдельная чистая функция: порядок «`toCore` до диска» важен для
/// безопасности (состояние процесса — текущий каталог, текущий диск — не должно
/// решать, какому каталогу агент доверяет), и его проверяют таблицей на Linux с
/// `HostPaths.windows` и фейковым `resolve`.
///
/// Как использовать: `ConfigLoader._withCanonicalTrust` вызывает её для каждого
/// строкового элемента глобального слоя; [resolve] — шов «раскрыть ссылки пути
/// хоста» (`Directory(p).resolveSymbolicLinksSync()`; `null` — каталога нет).
library;

import 'package:codelab_agent_core/codelab_agent_core.dart' show HostPaths;

/// Итог обработки элемента `trusted_projects`.
sealed class CanonicalTrustedEntry {
  const CanonicalTrustedEntry();
}

/// Элемент принят: [path] — канонический путь ядра.
final class TrustedEntryPath extends CanonicalTrustedEntry {
  const TrustedEntryPath(this.path);

  final String path;
}

/// Элемент не абсолютен: проблема загрузки [message]
/// (`expected an absolute path`), не предупреждение.
final class TrustedEntryProblem extends CanonicalTrustedEntry {
  const TrustedEntryProblem(this.message);

  final String message;
}

/// Элемент не поддержан: отбрасывается с предупреждением
/// `config.trusted_projects.unsupported_path` и текстом [message].
final class TrustedEntryUnsupported extends CanonicalTrustedEntry {
  const TrustedEntryUnsupported(this.message);

  final String message;
}

/// Шаги D6 для [entry]; [home] — домашний каталог хоста для `~`.
CanonicalTrustedEntry canonicalTrustedEntry(
  String entry, {
  required String? home,
  required HostPaths hostPaths,
  required String? Function(String hostPath) resolve,
}) => TrustedEntryPath(entry);
