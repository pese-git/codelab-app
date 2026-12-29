/// Канонизация одного элемента `trusted_projects` (design.md change
/// `unify-host-paths`, D6 «Доверие: порядок перевода»).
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

import 'package:codelab_agent_core/codelab_agent_core.dart'
    show Err, HostPathRejection, HostPaths, Ok, hostPathRejectionText;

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
///
/// Порядок: раскрыть `~`, затем `toCore` (отказ — проблема либо предупреждение,
/// диск не тронут), затем [resolve] по строке хоста и `toCoreResolved`
/// результата. Если каталога нет, остаётся лексический путь ядра. Отказ
/// перевода результата (цель — UNC, префикс устройства) — предупреждение:
/// доверие fail-closed, элемент в дерево не попадает.
CanonicalTrustedEntry canonicalTrustedEntry(
  String entry, {
  required String? home,
  required HostPaths hostPaths,
  required String? Function(String hostPath) resolve,
}) {
  final expanded =
      home != null &&
          home.isNotEmpty &&
          (entry == '~' || entry.startsWith('~/'))
      ? '$home${entry.substring(1)}'
      : entry;
  switch (hostPaths.toCore(expanded)) {
    case Err(:final error):
      return _rejected(error.reason, notAbsoluteIsProblem: true);
    case Ok(value: final lexical):
      final resolved = resolve(expanded);
      if (resolved == null) {
        return TrustedEntryPath(lexical);
      }
      return switch (hostPaths.toCoreResolved(resolved)) {
        Ok(:final value) => TrustedEntryPath(value),
        Err(:final error) => _rejected(
          error.reason,
          notAbsoluteIsProblem: false,
        ),
      };
  }
}

/// Причина отказа -> итог: UNC, устройства и недопустимые сегменты — всегда
/// предупреждение; «не абсолютен» у исходной строки — проблема, у результата
/// раскрытия ссылок — предупреждение (пользователь записал абсолютный путь).
CanonicalTrustedEntry _rejected(
  HostPathRejection reason, {
  required bool notAbsoluteIsProblem,
}) => switch (reason) {
  HostPathRejection.unc ||
  HostPathRejection.device => const TrustedEntryUnsupported(
    'ignored: UNC and device paths are not supported',
  ),
  HostPathRejection.invalidSegment => const TrustedEntryUnsupported(
    'ignored: invalid Windows path segment',
  ),
  _ =>
    notAbsoluteIsProblem
        ? const TrustedEntryProblem('expected an absolute path')
        // Формулировка причины — единая, из ядра (`hostPathRejectionText`).
        : TrustedEntryUnsupported(
            'ignored: the resolved path is ${hostPathRejectionText(reason)}',
          ),
};
