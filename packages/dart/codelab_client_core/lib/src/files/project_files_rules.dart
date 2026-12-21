import 'dart:convert';
import 'dart:typed_data';

import 'package:path/path.dart' as p show posix, windows, Context;

import 'project_files.dart';

/// Сколько первых байт файла проверяется на NUL при классификации.
///
/// Почему 8 КиБ: этого хватает, чтобы заметить двоичный формат по заголовку,
/// и мало, чтобы проверка стоила заметного времени (design.md change
/// `add-file-preview-and-tree`, D4).
const _binarySniffBytes = 8 * 1024;

/// Приводит относительный путь к виду «POSIX от корня без `.` и `//`».
///
/// Почему: путь приходит из UI и от вызовов агента; выход за корень через `..`
/// должен отклоняться до обращения к диску (D3, шаг 1; требование
/// `workspace-file-browser` «Граница рабочей папки браузера»). Правило —
/// сама функция не использует `package:path` (стиль пути здесь не нужен: вход
/// уже относительный и POSIX-подобный), поэтому она web-безопасна и общая для
/// всех реализаций [ProjectFiles] (D1, D4).
///
/// Для чего: первая, лексическая линия границы; вторую (realpath) держит
/// реализация порта.
///
/// Как использовать: `''` — сам корень. Сегменты `.` и пустые отбрасываются,
/// `..` снимает предыдущий сегмент; `..` выше корня, `\0` или абсолютный
/// путь дают [ProjectFilesFailure] `invalidPath`.
String normalizeRelativePath(String path) {
  if (path.contains('\u0000') || path.startsWith('/')) {
    throw ProjectFilesFailure(ProjectFilesFailureKind.invalidPath, path);
  }
  final out = <String>[];
  for (final segment in path.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      if (out.isEmpty) {
        throw ProjectFilesFailure(ProjectFilesFailureKind.invalidPath, path);
      }
      out.removeLast();
      continue;
    }
    out.add(segment);
  }
  return out.join('/');
}

/// Решает, что показать в просмотре, по голове файла и его размеру.
///
/// Почему: политика «двоичный / слишком большой / текст» нужна всем
/// реализациям порта одинаковая и проверяема без файловой системы (D4).
/// Расширение файла не учитывается: `notes.txt` с NUL — двоичный.
///
/// Как использовать: [head] — не меньше `min(size, maxBytes + 1)` первых
/// байт файла (реализация читает не больше `maxBytes + 1`); [size] — полный
/// размер файла. Порядок: NUL в первых 8 КиБ → [BinaryPreview]; иначе
/// `size > maxBytes` → [TooLargePreview]; иначе [TextPreview] в UTF-8 с
/// заменой неверных байт на U+FFFD.
FilePreview classifyPreview(
  Uint8List head, {
  required int size,
  int maxBytes = 1 << 20,
}) {
  final sniff = head.length < _binarySniffBytes
      ? head.length
      : _binarySniffBytes;
  for (var i = 0; i < sniff; i++) {
    if (head[i] == 0) return BinaryPreview(size);
  }
  if (size > maxBytes) return TooLargePreview(size);
  return TextPreview(utf8.decode(head, allowMalformed: true));
}

/// Похоже ли имя файла на файл с секретами: `.env*`, `*.pem`, `*.key`, `id_*`.
///
/// Почему: решение Q3 — такие файлы показываются как есть, но с
/// предупреждением; правило одно на браузер и будущие вложения (D-12,
/// `maybeSecret` §12.1.7), чтобы они не разошлись (D5).
///
/// Как использовать: передавать имя без каталога (`ProjectEntry.name`).
/// Регистр не учитывается (Q15): `.ENV` и `Server.PEM` совпадают, потому что
/// на файловых системах без учёта регистра это те же файлы.
bool isMaybeSecretFileName(String name) {
  final lower = name.toLowerCase();
  return lower.startsWith('.env') ||
      lower.endsWith('.pem') ||
      lower.endsWith('.key') ||
      lower.startsWith('id_');
}

/// Переводит абсолютный путь места вызова в путь от корня браузера.
///
/// Почему: ACP `ToolCallLocation.path` абсолютный и может идти через другой
/// путь к той же папке (macOS: `/tmp` и `/private/tmp`), поэтому снимается
/// префикс либо [sessionCwd], либо канонического [root] (D8 change
/// `add-file-preview-and-tree`).
///
/// Путь приходит в форме ОС хоста агента (на Windows — `C:\proj\src\a.dart`),
/// поэтому стиль выбирается один раз на вызов: по [sessionCwd], а при пустом
/// [sessionCwd] — по [root] (D1 change `unify-client-host-paths`). Угадывание
/// по виду строки здесь допустимо: клиент сравнивает путь с тем, что сам
/// отправил агенту, а результат идёт в выбор файла в дереве, не в containment.
/// Явные контексты, а не верхнеуровневые функции `path`: те берут стиль из ОС
/// процесса (D4).
///
/// Для чего: «Open file» и Following открывают в Files только то, что внутри
/// корня; окончательную проверку делает реализация порта (D3).
///
/// Как использовать: [sessionCwd] и [root] — абсолютные пути; пустая база
/// пропускается. Возвращает POSIX-путь от корня (с `/` и для Windows —
/// контракт [normalizeRelativePath] и порта) или `null`, если путь
/// относительный, вне обеих баз, выходит за корень через `..` или указывает на
/// сам корень (место вызова — файл), либо результат не относительный: при
/// стиле Windows — корень диска или `:` в сегменте (`C:\proj\D:\x`,
/// `a.txt:stream`), при POSIX — сегмент-буква диска (`/proj/C:/Windows`);
/// прочие `:` и `\` в именах POSIX допустимы. `relative` вызывается только после
/// `isWithin` (D2): для относительного пути он бросает, для пути с другого
/// диска или формы ядра (`/c/proj/a`) искажает результат.
String? relativeToRoot(
  String absolutePath, {
  required String sessionCwd,
  required String root,
}) {
  final ctx = _contextOf(sessionCwd.isNotEmpty ? sessionCwd : root);
  for (final base in [sessionCwd, root]) {
    // Пустая база принимала бы любой абсолютный путь.
    if (base.isEmpty) continue;
    if (!ctx.isWithin(base, absolutePath)) continue;
    try {
      final raw = ctx.relative(absolutePath, from: base);
      final segments = ctx.split(raw);
      // `C:\proj\D:\x` лексически внутри корня, но `relative` отдаёт путь с
      // буквой диска. Windows: корень диска или `:` в сегменте (в том числе
      // `a.txt:stream`) — как `resolveLexicallyInsideRoot` codelab_client_io.
      // POSIX: `:` и `\` в именах законны (`a:b.dart`), отклоняется только
      // сегмент-буква диска (`/proj/C:/Windows`: агент на POSIX, клиент на
      // Windows).
      final rejected = ctx == p.windows
          ? ctx.rootPrefix(raw).isNotEmpty ||
                segments.any((s) => s.contains(':'))
          : segments.any(_isDriveLetterSegment);
      if (rejected) continue;
      final relative = normalizeRelativePath(segments.join('/'));
      return relative.isEmpty ? null : relative;
    } on ProjectFilesFailure {
      continue;
    }
  }
  return null;
}

/// Сегмент пути POSIX, равный букве диска (`C:`).
bool _isDriveLetterSegment(String segment) =>
    RegExp(r'^[A-Za-z]:$').hasMatch(segment);

/// Корень диска Windows (`X:\` или `X:/`); вынесен, чтобы не пересобирать
/// выражение на каждый вызов.
final _driveRoot = RegExp(r'^[A-Za-z]:[\\/]');

/// Стиль путей по базе (D1): корень диска `X:\` / `X:/` или UNC — Windows,
/// иначе POSIX. Те же правила у `ToolRowFormatter`; файлы не делят функцию,
/// чтобы не расширять публичный барель kit.
p.Context _contextOf(String base) {
  final drive = _driveRoot.hasMatch(base);
  final unc = base.startsWith(r'\\') || base.startsWith('//');
  return drive || unc ? p.windows : p.posix;
}

/// Упорядочивает записи перечисления: папки, затем остальное, по имени без
/// учёта регистра (D2).
///
/// Как использовать: реализация порта вызывает перед усечением до
/// `maxEntries`, чтобы «лишними» оказывались последние по порядку. Равные без
/// учёта регистра различаются по точному имени — порядок детерминирован.
/// Исходный список не меняется.
List<ProjectEntry> sortProjectEntries(Iterable<ProjectEntry> entries) {
  int rank(ProjectEntry e) => e.kind == ProjectEntryKind.directory ? 0 : 1;
  return entries.toList()..sort((a, b) {
    final byKind = rank(a).compareTo(rank(b));
    if (byKind != 0) return byKind;
    final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    return byName != 0 ? byName : a.name.compareTo(b.name);
  });
}
