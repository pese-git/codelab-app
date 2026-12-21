/// Пути ядра в формате POSIX (§4.4). Хост переводит свои пути
/// в абсолютные пути с разделителем `/` до передачи ядру.
library;

/// Нормализует [path] относительно абсолютного пути [base].
///
/// Пустые сегменты и `.` пропускаются, `..` убирает предыдущий сегмент,
/// но не поднимается выше корня. Для `~` и `~/…` возвращает `null`.
/// Символические ссылки не раскрывает.
String? normalizePath(String base, String path) {
  if (path == '~' || path.startsWith('~/')) {
    return null;
  }
  final full = path.startsWith('/') ? path : '$base/$path';
  final segments = <String>[];
  for (final segment in full.split('/')) {
    if (segment.isEmpty || segment == '.') {
      continue;
    }
    if (segment == '..') {
      if (segments.isNotEmpty) {
        segments.removeLast();
      }
      continue;
    }
    segments.add(segment);
  }
  return '/${segments.join('/')}';
}

/// Совпадает ли [path] с [root] или лежит внутри него.
///
/// Оба пути должны быть абсолютными и нормализованными через [normalizePath].
/// Сравнение учитывает границы сегментов, поэтому `/proj_evil` вне `/proj`.
bool isInside(String root, String path) =>
    root == '/' || path == root || path.startsWith('$root/');

/// [path] relative to [root] for output; `.` for the root itself and the
/// absolute path for anything outside it.
String relativeTo(String root, String path) {
  if (path == root) {
    return '.';
  }
  if (!isInside(root, path)) {
    return path;
  }
  return path.substring(root == '/' ? 1 : root.length + 1);
}

/// The parent of a normalized absolute path; the root is its own parent.
String parentOf(String path) {
  final i = path.lastIndexOf('/');
  return i <= 0 ? '/' : path.substring(0, i);
}
