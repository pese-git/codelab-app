import '../connection/connection_profile.dart';

/// Сколько недавних проектов хранится (add-open-project-picker/design.md,
/// Decision 4).
const recentProjectsLimit = 10;

/// Сливает два списка недавних проектов по общему правилу (D5).
///
/// Почему в kit: правило «последний первым, не больше [recentProjectsLimit]»
/// общее для app и CLI, а `codelab_client_io` политики не содержит
/// (`codelab_client_io/AGENTS.md` §2); функция без `dart:io` держит
/// `codelab_client_core` web-безопасным.
///
/// Правило: одна запись на путь (точное сравнение строк) с наибольшим
/// `lastOpenedAt`; порядок — по `lastOpenedAt` по убыванию, при равенстве —
/// порядок появления (сначала записи [a]); затем первые
/// [recentProjectsLimit]. Входы не изменяются. Повторное слияние результата
/// с теми же входами ничего не меняет (идемпотентность).
///
/// Как использовать: `record(path)` хранилища —
/// `mergeRecentProjects([RecentProject(path, now)], current)`.
List<RecentProject> mergeRecentProjects(
  Iterable<RecentProject> a,
  Iterable<RecentProject> b,
) {
  // Ключ — путь; значение хранит порядок первого появления для
  // детерминированной ничьей (`List.sort` в Dart не стабилен).
  final best = <String, (int, RecentProject)>{};
  var index = 0;
  for (final project in [...a, ...b]) {
    final known = best[project.path];
    if (known == null) {
      best[project.path] = (index, project);
    } else if (project.lastOpenedAt.isAfter(known.$2.lastOpenedAt)) {
      best[project.path] = (known.$1, project);
    }
    index++;
  }
  final entries = best.values.toList()
    ..sort((x, y) {
      final byTime = y.$2.lastOpenedAt.compareTo(x.$2.lastOpenedAt);
      return byTime != 0 ? byTime : x.$1.compareTo(y.$1);
    });
  return [for (final entry in entries.take(recentProjectsLimit)) entry.$2];
}

/// Папка, которую пользователь открывал как проект, и когда.
final class RecentProject {
  const RecentProject({required this.path, required this.lastOpenedAt});

  factory RecentProject.fromJson(Map<String, Object?> json) => RecentProject(
    path: json['path']! as String,
    lastOpenedAt: DateTime.parse(json['lastOpenedAt']! as String),
  );

  final String path;
  final DateTime lastOpenedAt;

  Map<String, Object?> toJson() => {
    'path': path,
    'lastOpenedAt': lastOpenedAt.toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      other is RecentProject &&
      other.path == path &&
      other.lastOpenedAt == lastOpenedAt;

  @override
  int get hashCode => Object.hash(path, lastOpenedAt);
}

/// Порт хранилища недавних проектов, переживающего перезапуск клиента.
///
/// Почему: список общий у app и CLI и лежит в одном файле
/// `$CODELAB_HOME/recent_projects.json` (`JsonFileRecentProjectsStore` из
/// `codelab_client_io`; change `share-recent-projects-store`, D1); правило
/// «последний открытый — первым, не больше [recentProjectsLimit]» общее
/// (add-open-project-picker/design.md, Decision 4) и задано
/// [mergeRecentProjects].
///
/// Для чего: хост не знает, где и как хранится список, и подменяет
/// реализацию двойником в тестах.
///
/// Как использовать: [record] после выбора проекта; [load] не обязан
/// возвращать список по порядку — сортировку по `lastOpenedAt` делает
/// вызывающий.
abstract interface class RecentProjectsStore {
  Future<List<RecentProject>> load();

  /// Отмечает [path] как только что открытый: переносит его в начало и
  /// отбрасывает самые старые записи сверх [recentProjectsLimit].
  Future<void> record(String path);
}

/// Порт хранилища профилей подключения.
///
/// Почему: CLI выбирает агента по сохранённому профилю
/// (`codelab --agent <id>`, этап 6), а app показывает те же профили на
/// странице «Connection»; секреты в профиль не попадают — только ссылки
/// (design D8). Файл общий (`$CODELAB_HOME/profiles.json`), поэтому оба
/// клиента видят одни и те же данные (design.md change
/// `add-app-settings-shell`, D7).
///
/// Как использовать: [save] заменяет профиль с тем же `id` на месте или
/// добавляет новый в конец; [load] возвращает профили в порядке хранения и
/// ничего не прячет — в том числе прежнюю запись `default`, которую
/// потребитель отделяет через `usableStoredProfiles`; [remove] удаляет
/// профиль по `id` без проверки резерва (`codelab profiles remove`, design.md
/// change `add-codelab-cli`, D4; так удаляется и запись `default`, D21).
/// Реализация [save] отклоняет профиль с зарезервированным id
/// (`reservedProfileIds`) `ArgumentError`.
abstract interface class ProfileStore {
  Future<List<ConnectionProfile>> load();

  Future<void> save(ConnectionProfile profile);

  /// `true` — профиль с [id] был и удалён; `false` — такого профиля нет.
  Future<bool> remove(String id);
}

/// Хранилище, которое назначает идентификатор при создании профиля.
///
/// [create] возвращает фактически записанную запись с instanceId и
/// отклоняет занятый id, в отличие от обновления через [ProfileStore.save].
abstract interface class ProfileCreationStore implements ProfileStore {
  Future<ConnectionProfile> create(ConnectionProfile profile);
}
