// Чистые правила лимита наблюдения панели Files: ключ, границы, дефолт и
// приведение значения (design.md change `add-file-tree-ignore-watch-follow`,
// D6).
//
// Почему отдельный файл: `ProjectFilesCubit` (application) использует только
// правила и не должен транзитивно тянуть адаптер `shared_preferences` из
// `file_browser_preferences.dart` (AGENTS.md §6).

/// Ключ `shared_preferences`: максимум одновременно наблюдаемых папок панели
/// Files (`int`).
const kWatchLimitKey = 'codelab.file_browser.watch_limit';

/// Лимит наблюдения по умолчанию; в него же приводится недопустимое значение.
const kDefaultWatchLimit = 256;

/// Верхний предел лимита: выше ОС откажет раньше (нативные хэндлы `inotify` и
/// аналоги), поэтому настройку выше поднимать бессмысленно.
const kMaxWatchLimit = 1024;

/// Приводит сохранённое или введённое значение лимита к диапазону [1, 1024].
///
/// Почему отдельная чистая функция: одно правило и для чтения хранилища, и для
/// ввода на странице «General», и для записи; у неё свой тест (design.md change
/// `add-file-tree-ignore-watch-follow`, D6).
///
/// Как использовать: любой `Object?` из хранилища или поля. Не `int`,
/// отсутствие и значение меньше 1 дают [kDefaultWatchLimit]; значение больше
/// [kMaxWatchLimit] даёт [kMaxWatchLimit]. Не бросает.
int normalizeWatchLimit(Object? value) {
  if (value is! int || value < 1) return kDefaultWatchLimit;
  return value > kMaxWatchLimit ? kMaxWatchLimit : value;
}
