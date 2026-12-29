import 'dart:io';

/// Построчный разбор workflow и composite action GitHub Actions.
///
/// Почему: сторож проверяет `.github/workflows/*.yml` и
/// `.github/actions/**/action.yml` (требования `testing-quality`
/// «Непрерывная интеграция» и «Гигиена workflow CI», `docs/architecture/
/// testing.md` §74). Пакета yaml в зависимостях сторожа нет, а правила
/// касаются формы файла (отступы, комментарий рядом с `uses:`), поэтому
/// разбор строковый и общий: каждый тест не повторяет свои регулярные
/// выражения (change `harden-ci-and-add-release-pipeline`, задача 1.1).
///
/// Для чего: даёт доступ к строкам, событиям `on:`, значениям `runs-on`,
/// джобам (`permissions:`, `environment:`, `timeout-minutes`, шаги с `env:` и
/// `uses:`) и блокам верхнего уровня (`permissions:`, `concurrency:`).
///
/// Как использовать: `WorkflowLines.read(File(...))` для файла или
/// `WorkflowLines.parse(path, text)` для текста. Разбор не проверяет
/// синтаксис YAML и рассчитан на стиль репозитория: отступ в два пробела,
/// блочные списки шагов. Строки-комментарии (`#`) не считаются данными.
class WorkflowLines {
  WorkflowLines._(this.path, this.lines);

  /// Разбирает [text] как содержимое файла [path] (путь нужен сообщениям).
  factory WorkflowLines.parse(String path, String text) =>
      WorkflowLines._(path, text.split('\n').map(_stripCr).toList());

  /// Читает [file]; вызывающий сам проверяет существование.
  factory WorkflowLines.read(File file) =>
      WorkflowLines.parse(file.path, file.readAsStringSync());

  /// Путь файла для сообщений о нарушениях.
  final String path;

  /// Все строки файла, включая комментарии.
  final List<String> lines;

  /// Ключи событий блока `on:` (отступ в два пробела).
  ///
  /// Падает `StateError`, если блока `on:` нет: это не workflow.
  Set<String> get events => {
    for (final line in _onBlock)
      if (RegExp(r'^  ([a-z_]+):').firstMatch(line) case final m?) m.group(1)!,
  };

  /// Строки `branches:` блока `on:` без комментариев и отступов.
  List<String> get onBranches => _onBlock
      .map((l) => l.split('#').first.trim())
      .where((l) => l.startsWith('branches:'))
      .toList();

  /// Значения `runs-on` всех джобов без комментариев.
  List<String> get runsOn => [
    for (final line in lines)
      if (RegExp(r'^\s*runs-on:\s*(.*)$').firstMatch(line) case final m?)
        m.group(1)!.split('#').first.trim(),
  ];

  /// Строки блока верхнего уровня [key] (`permissions`, `concurrency`, `env`)
  /// без заголовка; пусто, если блока нет. Однострочная форма
  /// `permissions: read-all` даёт одну строку со значением после двоеточия.
  List<String> topLevelBlock(String key) {
    final at = lines.indexWhere((l) => l.startsWith('$key:'));
    if (at < 0) return const [];
    final inline = lines[at].substring(key.length + 1).split('#').first.trim();
    if (inline.isNotEmpty) return [inline];
    return _indented(at + 1);
  }

  /// Номер строки (с единицы) блока верхнего уровня [key] или `null`, если
  /// блока нет. Нужен сообщениям о нарушениях: `файл:строка` вместо `:1`.
  int? topLevelLine(String key) {
    final at = lines.indexWhere((l) => l.startsWith('$key:'));
    return at < 0 ? null : at + 1;
  }

  /// Текст ключа [key] внутри блока верхнего уровня [block] (например,
  /// `group` в `concurrency`): значение в строке и вложенные строки глубже
  /// ключа, без комментариев; `null`, если ключа нет. Читает и блочную форму
  /// (`>-`, `|`).
  String? topLevelValue(String block, String key) =>
      _keyText(topLevelBlock(block), key);

  /// Джобы блока `jobs:` в порядке объявления.
  List<WorkflowJob> get jobs {
    final at = lines.indexWhere((l) => l.startsWith('jobs:'));
    if (at < 0) return const [];
    final result = <WorkflowJob>[];
    final end = at + 1 + _indented(at + 1).length;
    for (var i = at + 1; i < end; i++) {
      if (RegExp(r'^  ([A-Za-z0-9_-]+):\s*(#.*)?$').firstMatch(lines[i])
          case final m?) {
        var next = i + 1;
        while (next < end && !_isKeyAt(next, 2)) {
          next++;
        }
        result.add(
          WorkflowJob._(
            this,
            id: m.group(1)!,
            line: i + 1,
            bodyStart: i + 1,
            bodyEnd: next,
          ),
        );
      }
    }
    return result;
  }

  /// Все шаги файла: шаги джобов workflow или шаги `runs:` composite action.
  List<WorkflowStep> get steps => [
    if (jobs.isNotEmpty)
      for (final job in jobs) ...job.steps
    else
      ..._stepsIn(0, lines.length),
  ];

  /// Все ссылки `uses:` файла в порядке строк, локальные и внешние.
  List<WorkflowUses> get uses => [
    for (var i = 0; i < lines.length; i++) ?_usesAt(i),
  ];

  List<String> get _onBlock {
    final onAt = lines.indexOf('on:');
    if (onAt < 0) throw StateError('$path: блок on: не найден');
    final block = <String>[];
    for (var i = onAt + 1; i < lines.length; i++) {
      final line = lines[i];
      if (line.isNotEmpty && !line.startsWith(' ') && !line.startsWith('#')) {
        break;
      }
      block.add(line);
    }
    return block;
  }

  /// Строки с отступом (или пустые/комментарии) начиная с [from] до
  /// следующего ключа верхнего уровня.
  List<String> _indented(int from) {
    final block = <String>[];
    for (var i = from; i < lines.length; i++) {
      final line = lines[i];
      if (line.isNotEmpty && !line.startsWith(' ') && !line.startsWith('#')) {
        break;
      }
      block.add(line);
    }
    return block;
  }

  bool _isKeyAt(int i, int indent) {
    final line = lines[i];
    if (line.trim().isEmpty || line.trimLeft().startsWith('#')) return false;
    return _indentOf(line) <= indent;
  }

  WorkflowUses? _usesAt(int i) {
    final m = RegExp(
      r'^\s*(?:-\s+)?uses:\s*([^\s#]+)\s*(?:#\s*(.*?))?\s*$',
    ).firstMatch(lines[i]);
    if (m == null) return null;
    return WorkflowUses(
      path: path,
      line: i + 1,
      target: m.group(1)!.replaceAll(RegExp(r'''^["']|["']$'''), ''),
      comment: m.group(2),
    );
  }

  List<WorkflowStep> _stepsIn(int from, int to) {
    final stepsAt = [
      for (var i = from; i < to; i++)
        if (RegExp(r'^\s*steps:\s*(#.*)?$').hasMatch(lines[i])) i,
    ];
    final result = <WorkflowStep>[];
    for (final s in stepsAt) {
      final keyIndent = _indentOf(lines[s]);
      var end = s + 1;
      while (end < to &&
          (lines[end].trim().isEmpty ||
              lines[end].trimLeft().startsWith('#') ||
              _indentOf(lines[end]) > keyIndent ||
              (_indentOf(lines[end]) == keyIndent &&
                  lines[end].trimLeft().startsWith('- ')))) {
        end++;
      }
      int? dashIndent;
      final starts = <int>[];
      for (var i = s + 1; i < end; i++) {
        final l = lines[i];
        if (l.trimLeft().startsWith('- ')) {
          dashIndent ??= _indentOf(l);
          if (_indentOf(l) == dashIndent) starts.add(i);
        }
      }
      for (var k = 0; k < starts.length; k++) {
        final stop = k + 1 < starts.length ? starts[k + 1] : end;
        result.add(WorkflowStep._(this, starts[k], stop));
      }
    }
    return result;
  }
}

/// Джоб блока `jobs:`: идентификатор, номер строки и тело.
///
/// Для чего: проверки по джобу (`timeout-minutes`, `permissions:`,
/// `environment:`, шаги) без повторного поиска границ.
class WorkflowJob {
  WorkflowJob._(
    this._file, {
    required this.id,
    required this.line,
    required int bodyStart,
    required int bodyEnd,
  }) : _start = bodyStart,
       _end = bodyEnd;

  final WorkflowLines _file;
  final int _start;
  final int _end;

  /// Идентификатор джоба (ключ под `jobs:`).
  final String id;

  /// Номер строки (с единицы) заголовка джоба.
  final int line;

  /// Строки тела джоба без заголовка.
  List<String> get body => _file.lines.sublist(_start, _end);

  /// Значение ключа джоба с отступом в четыре пробела (`runs-on`,
  /// `timeout-minutes`, `environment`, `if`) без комментария; `null`, если
  /// ключа нет.
  String? scalar(String key) {
    for (final l in body) {
      if (RegExp('^    ${RegExp.escape(key)}:').hasMatch(l)) {
        return l.substring(l.indexOf(':') + 1).split('#').first.trim();
      }
    }
    return null;
  }

  /// Значение `runs-on` или `null`.
  String? get runsOn => scalar('runs-on');

  /// Есть ли у джоба `timeout-minutes`.
  bool get hasTimeout => scalar('timeout-minutes') != null;

  /// Окружение джоба (`environment:`): имя или `null`. Читается правилами
  /// защищённого окружения выпуска (задача 2.6). Форма с `name:` в
  /// подблоке тоже поддерживается.
  String? get environment {
    final inline = scalar('environment');
    if (inline != null && inline.isNotEmpty) return inline;
    final at = body.indexWhere((l) => RegExp(r'^    environment:').hasMatch(l));
    if (at < 0) return null;
    for (final l in body.skip(at + 1)) {
      if (_indentOf(l) <= 4 && l.trim().isNotEmpty) break;
      if (RegExp(r'^\s+name:\s*(.*)$').firstMatch(l) case final m?) {
        return m.group(1)!.split('#').first.trim();
      }
    }
    return null;
  }

  /// Строки блока `permissions:` джоба без заголовка; пусто, если блока нет.
  List<String> get permissions {
    final at = body.indexWhere((l) => RegExp(r'^    permissions:').hasMatch(l));
    if (at < 0) return const [];
    final inline = body[at].substring(body[at].indexOf(':') + 1).trim();
    if (inline.isNotEmpty && !inline.startsWith('#')) {
      return [inline.split('#').first.trim()];
    }
    final block = <String>[];
    for (final l in body.skip(at + 1)) {
      if (l.trim().isNotEmpty && _indentOf(l) <= 4) break;
      block.add(l);
    }
    return block;
  }

  /// Значение переменной блока `env:` самого джоба (отступ четыре пробела,
  /// не шага) без комментария; `null`, если блока или переменной нет.
  ///
  /// Почему: `PROCESSOR_ARCHITECTURE` у целей Windows ARM задаётся на уровне
  /// джоба, чтобы дойти и до composite `prepare` (change
  /// `add-windows-arm64-release`, D2, D3); правило D11.3 читает её отсюда.
  String? envValue(String name) {
    final at = body.indexWhere(
      (l) => RegExp(r'^    env:\s*(#.*)?$').hasMatch(l),
    );
    if (at < 0) return null;
    for (final l in body.skip(at + 1)) {
      if (l.trim().isEmpty || l.trimLeft().startsWith('#')) continue;
      if (_indentOf(l) <= 4) break;
      final m = RegExp('^\\s+${RegExp.escape(name)}:\\s*(.*)\$').firstMatch(l);
      if (m != null) return m.group(1)!.split('#').first.trim();
    }
    return null;
  }

  /// Элементы `strategy.matrix.include` джоба: каждый элемент — карта
  /// «ключ → значение» (без кавычек и комментариев); пусто, если матрицы
  /// `include` нет.
  ///
  /// Почему: правило «Windows arm64 в сборке» (D11.3) проверяет поля цели
  /// (`os`, `processor-architecture`, `arch`) в матрицах `build-desktop` и
  /// `build-cli`. Разбор рассчитан на стиль репозитория: элемент начинается
  /// строкой `- ключ: значение`, остальные ключи — глубже; вложенные
  /// структуры внутри элемента не поддерживаются.
  List<Map<String, String>> get matrixInclude {
    final lines = body;
    final at = lines.indexWhere(
      (l) => RegExp(r'^\s+include:\s*(#.*)?$').hasMatch(l),
    );
    if (at < 0) return const [];
    final includeIndent = _indentOf(lines[at]);
    final result = <Map<String, String>>[];
    Map<String, String>? current;
    for (final l in lines.skip(at + 1)) {
      if (l.trim().isEmpty || l.trimLeft().startsWith('#')) continue;
      final isDash = l.trimLeft().startsWith('- ');
      final indent = _indentOf(l);
      if (indent < includeIndent || (indent == includeIndent && !isDash)) {
        break;
      }
      final text = isDash ? l.trimLeft().substring(2) : l.trim();
      if (isDash) result.add(current = <String, String>{});
      final m = RegExp(r'^([A-Za-z0-9_-]+):\s*(.*)$').firstMatch(text);
      if (m == null || current == null) continue;
      current[m.group(1)!] = m
          .group(2)!
          .split('#')
          .first
          .trim()
          .replaceAll(RegExp('''^["']|["']\$'''), '');
    }
    return result;
  }

  /// Шаги джоба.
  List<WorkflowStep> get steps => _file._stepsIn(_start, _end);
}

/// Шаг джоба или composite action: границы и ключи шага.
///
/// Почему: правила гигиены смотрят внутрь шага (`with:`, `env:`, `run:`), а
/// границы шага в построчном разборе надо искать один раз, а не в каждой
/// проверке.
///
/// Как использовать: берётся из `WorkflowJob.steps` или `WorkflowLines.steps`;
/// `withValue`/`envValue`/`text` дают значения ключей, `uses` — ссылку.
class WorkflowStep {
  WorkflowStep._(this._file, this._start, this._end);

  final WorkflowLines _file;
  final int _start;
  final int _end;

  /// Номер строки (с единицы) первой строки шага (`- ...`).
  int get line => _start + 1;

  /// Строки шага.
  List<String> get body => _file.lines.sublist(_start, _end);

  /// Ссылка `uses:` шага или `null`.
  WorkflowUses? get uses {
    for (var i = _start; i < _end; i++) {
      if (_file._usesAt(i) case final u?) return u;
    }
    return null;
  }

  /// Значение ключа шага `with:` (`persist-credentials`, `key`) без
  /// комментариев; блочная форма (`|`, `>-`) даёт текст вместе с вложенными
  /// строками. `null`, если ключа в `with:` нет.
  String? withValue(String key) => _nested('with', key);

  /// Значение переменной блока `env:` шага; `null`, если её нет.
  String? envValue(String name) => _nested('env', name);

  /// Имена переменных блока `env:` шага (значения секретов не читаются);
  /// используется правилами секретов выпуска (задача 2.6).
  List<String> get envNames {
    final at = body.indexWhere(
      (l) => RegExp(r'^\s*(?:-\s+)?env:\s*(#.*)?$').hasMatch(l),
    );
    if (at < 0) return const [];
    final keyIndent = _indentOf(body[at].replaceFirst('- ', '  '));
    final names = <String>[];
    for (final l in body.skip(at + 1)) {
      if (l.trim().isEmpty || l.trimLeft().startsWith('#')) continue;
      if (_indentOf(l) <= keyIndent) break;
      if (RegExp(r'^\s*([A-Za-z_][A-Za-z0-9_]*):').firstMatch(l)
          case final m?) {
        names.add(m.group(1)!);
      }
    }
    return names;
  }

  /// Текст ключа [key] внутри блока шага [block] (`with`, `env`); общий с
  /// остальными разборами `_keyText`.
  String? _nested(String block, String key) {
    final at = body.indexWhere(
      (l) => RegExp('^\\s*(?:-\\s+)?$block:\\s*(#.*)?\$').hasMatch(l),
    );
    if (at < 0) return null;
    final keyIndent = _indentOf(body[at].replaceFirst('- ', '  '));
    final inner = <String>[];
    for (final l in body.skip(at + 1)) {
      if (l.trim().isEmpty || l.trimLeft().startsWith('#')) continue;
      if (_indentOf(l) <= keyIndent) break;
      inner.add(l);
    }
    return _keyText(inner, key);
  }

  /// Текст ключа верхнего уровня шага ([key], например `run`): значение и
  /// вложенные строки; `null`, если ключа нет.
  String? text(String key) => _keyText(body, key);
}

/// Ссылка `uses:` с местом в файле.
///
/// Почему: закрепление по SHA проверяется по тексту ссылки и комментарию
/// версии в той же строке, а сообщение о нарушении называет файл и строку.
///
/// Как использовать: из `WorkflowLines.uses` или `WorkflowStep.uses`;
/// `isLocal` отделяет `./…`, `ref` — часть после `@`.
class WorkflowUses {
  WorkflowUses({
    required this.path,
    required this.line,
    required this.target,
    required this.comment,
  });

  /// Путь файла.
  final String path;

  /// Номер строки с единицы.
  final int line;

  /// Значение `uses:` без кавычек: `owner/repo@ref` или `./локальный/путь`.
  final String target;

  /// Комментарий после значения без `#`; `null`, если комментария нет.
  final String? comment;

  /// Локальный action (`./…`).
  bool get isLocal => target.startsWith('./');

  /// Ссылка после `@` или `null`.
  String? get ref {
    final at = target.lastIndexOf('@');
    return at < 0 ? null : target.substring(at + 1);
  }
}

/// Текст ключа [key] в [block]: значение в строке ключа и все следующие
/// строки глубже него, без `#`-хвостов, через пробел; `null`, если ключа нет.
///
/// Почему общий: цельная форма и блочные скаляры (`>-`, `|`) нужны и для
/// `concurrency`, и для `with:` шага, и для `run:`; один разбор вместо трёх.
String? _keyText(List<String> block, String key) {
  final at = block.indexWhere(
    (l) => RegExp('^\\s*(?:-\\s+)?${RegExp.escape(key)}:').hasMatch(l),
  );
  if (at < 0) return null;
  final head = block[at];
  final headIndent = _indentOf(head.replaceFirst('- ', '  '));
  final buf = StringBuffer(
    head.substring(head.indexOf(':') + 1).split('#').first.trim(),
  );
  for (final l in block.skip(at + 1)) {
    if (l.trim().isEmpty) continue;
    if (_indentOf(l) <= headIndent) break;
    final code = l.split('#').first.trim();
    if (code.isNotEmpty) buf.write(' $code');
  }
  return buf.toString().trim();
}

int _indentOf(String line) => line.length - line.trimLeft().length;

String _stripCr(String l) =>
    l.endsWith('\r') ? l.substring(0, l.length - 1) : l;
