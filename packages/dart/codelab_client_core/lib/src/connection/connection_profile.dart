import 'package:freezed_annotation/freezed_annotation.dart';

import 'remote_cwd.dart';

part 'connection_profile.freezed.dart';

/// Профиль подключения к агенту: что запустить или куда подключиться.
///
/// Почему: app и будущий CLI описывают агента одинаково, а превращение
/// описания в транспорт зависит от платформы (процесс, сокет). Профиль —
/// чистые данные, транспорт из него строит [TransportResolver]
/// (`09-10`, «Публичный API `codelab_client_core`»; design D8).
///
/// Для чего: вход `ClientWorkspace.connect`/`reconnect` и ключ выбора
/// резолвера. Секреты в профиле не хранятся: у [WebSocketProfile] только
/// ссылка [WebSocketProfile.tokenRef], значение даёт `SecretSource`.
///
/// Как использовать: app собирает профиль из формы подключения перед
/// `connect`; [id] — стабильный ключ хранения профилей, [label] — имя для
/// UI и диагностики.
@freezed
sealed class ConnectionProfile with _$ConnectionProfile {
  const ConnectionProfile._();

  /// Агент — дочерний процесс с ACP поверх stdin/stdout.
  ///
  /// [runInProjectDirectory] — процесс стартует в папке проекта, иначе в
  /// рабочей папке клиента (как переключатель app «Run agent from project
  /// directory»).
  @Assert('remoteCwd == null || !runInProjectDirectory')
  const factory ConnectionProfile.stdio({
    required String id,
    required String label,
    required String command,
    @Default([]) List<String> args,
    @Default({}) Map<String, String> env,
    @Default(false) bool runInProjectDirectory,
    RemoteCwd? remoteCwd,
    String? instanceId,
  }) = StdioProfile;

  /// Агент за WebSocket-адресом [uri]; [tokenRef] — ссылка на Bearer-токен
  /// в `SecretSource`, `null` — подключение без токена.
  const factory ConnectionProfile.webSocket({
    required String id,
    required String label,
    required Uri uri,
    String? tokenRef,
    RemoteCwd? remoteCwd,
    String? instanceId,
  }) = WebSocketProfile;

  /// Встроенный агент в процессе клиента (design.md change
  /// `add-embedded-agent-mode`, D7).
  ///
  /// Почему: это чистые данные — kit не знает ядра агента. [hostProfile] —
  /// строка с именем профиля хоста (`embedded-cli`, `embedded-app-desktop`);
  /// смысл ей придаёт открыватель из composition root клиента.
  ///
  /// Как использовать: профиль открывает только `EmbeddedTransportResolver`
  /// хоста; `ConfigTransportResolver` его не поддерживает, а
  /// `ProfileStore` не сохраняет (встроенный агент выбирается словом
  /// `embedded`, а не записью).
  const factory ConnectionProfile.embedded({
    required String id,
    required String label,
    required String hostProfile,
  }) = EmbeddedProfile;
}

/// `scheme://host[:port]` адреса [uri] без userinfo, пути, query и fragment;
/// IPv6-хост — в квадратных скобках (`ws://[::1]:8765`).
///
/// Почему: путь и query адреса могут нести токен, а userinfo — пароль, и в
/// текст для человека (экран настроек, stderr CLI, журналы) они попадать не
/// должны (AGENTS.md §10, §16; design.md change `add-app-settings-shell`, D10,
/// D17). `Uri.host` отдаёт IPv6 без скобок, и без них `::1:8765` был бы
/// неоднозначен.
///
/// Для чего: единственная формула origin для app и CLI.
///
/// Как использовать: `profileOrigin(profile.uri)` везде, где адрес
/// WebSocket-профиля показывается человеку; порт печатается, только если он
/// указан явно.
String profileOrigin(Uri uri) {
  final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
  return '${uri.scheme}://$host${uri.hasPort ? ':${uri.port}' : ''}';
}

/// Режим выбирается только явным указанием папки агента.
/// Встроенный агент всегда использует локальный проект.
extension ProfileWorkspace on ConnectionProfile {
  RemoteCwd? get remoteCwd => switch (this) {
    StdioProfile(:final remoteCwd) ||
    WebSocketProfile(:final remoteCwd) => remoteCwd,
    EmbeddedProfile() => null,
  };

  bool get isRemote => remoteCwd != null;

  /// Идентификатор сохранённого удалённого назначения (D2).
  String? get instanceId => switch (this) {
    StdioProfile(:final instanceId) ||
    WebSocketProfile(:final instanceId) => instanceId,
    EmbeddedProfile() => null,
  };
}
