import 'package:codelab_client_acp/codelab_client_acp.dart' show Logger;
import 'package:codelab_client_core/codelab_client_core.dart'
    show
        ConnectionProfile,
        ProfileStore,
        ProfileWorkspace,
        usableStoredProfiles;

import '../../../core/platform/connection_preferences.dart';
import 'embedded_profile.dart';

/// Автостарт другого назначения мог бы открыть локальные ресурсы агенту.
/// До явного выбора блокируем запуск, не стирая ключ (D2).
final class DefaultProfileUnavailable implements Exception {
  const DefaultProfileUnavailable();
}

final _marker = RegExp(r'^remote:([^:]+):([a-f0-9]{32})$');

/// В preferences попадает только идентификатор записи, без пути и адреса.
String defaultProfileKey(ConnectionProfile profile) {
  if (!profile.isRemote) return profile.id;
  final instance = profile.instanceId;
  if (instance == null) throw const DefaultProfileUnavailable();
  return 'remote:${profile.id}:$instance';
}

/// Возвращает null только для исчезнувшего обычного id. Для старых профилей
/// с двоеточием важен весь ключ, а не один префикс.
ConnectionProfile? storedDefault(String key, List<ConnectionProfile> stored) {
  final exact = stored.where((p) => p.id == key).firstOrNull;
  final match = _marker.firstMatch(key);
  if (exact != null) {
    if (exact.isRemote || match != null) {
      throw const DefaultProfileUnavailable();
    }
    return exact;
  }
  if (match != null) {
    final remote = stored.where((p) => p.id == match[1]).firstOrNull;
    if (remote != null && remote.isRemote && remote.instanceId == match[2]) {
      return remote;
    }
  }
  if (key.startsWith('remote:')) throw const DefaultProfileUnavailable();
  return null;
}

/// Единый выбор профиля для автозапуска и страниц настроек. Недоступная
/// удалённая цель требует явного решения пользователя (D2).
final class DefaultProfileResolver {
  DefaultProfileResolver({
    required ProfileStore store,
    required ConnectionPreferences preferences,
    Logger? logger,
  }) : _store = store,
       _preferences = preferences,
       _logger = logger;

  final ProfileStore _store;
  final ConnectionPreferences _preferences;
  final Logger? _logger;

  Future<ConnectionProfile> resolve() async {
    String? id;
    try {
      id = await _preferences.loadDefaultProfileId();
      if (id == null || id == embeddedProfileId) {
        return embeddedConnectionProfile;
      }
      final stored = usableStoredProfiles(await _store.load()).usable;
      final profile = storedDefault(id, stored);
      if (profile != null) return profile;
      // Профиль удалили (например, из CLI): ключ без профиля сбрасывается.
      await _preferences.saveDefaultProfileId(null);
      _logger?.info('connection_profile.default_reset');
    } on Object catch (error) {
      _logger?.warning(
        'connection_profile.default_unresolved',
        context: {'error_type': error.runtimeType.toString()},
      );
      if (error is DefaultProfileUnavailable ||
          id?.startsWith('remote:') == true) {
        throw const DefaultProfileUnavailable();
      }
    }
    return embeddedConnectionProfile;
  }
}
