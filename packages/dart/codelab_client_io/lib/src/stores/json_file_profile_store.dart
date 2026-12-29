import 'dart:math';

import 'package:codelab_client_core/codelab_client_core.dart';

import 'json_file.dart';

/// [ProfileStore] в JSON-файле.
///
/// Почему: CLI хранит профили подключения в `~/.codelab/profiles.json`
/// (`09-10`, задача 5.8); секреты в файл не попадают — у `WebSocketProfile`
/// только ссылка `tokenRef` (design D8 change `extract-acp-client-kit`).
///
/// Как использовать: `JsonFileProfileStore('<home>/.codelab/profiles.json')`;
/// формат — `{"version": 1, "profiles": [...]}`. Нет файла — пустой список;
/// битый файл или неизвестный вид профиля — `FormatException`. [save]
/// отклоняет `EmbeddedProfile` и зарезервированный id (`reservedProfileIds`)
/// `ArgumentError`, файл при этом не меняется; [load] возвращает прежнюю
/// запись `default` как есть, а [remove] её удаляет (D21).
final class JsonFileProfileStore implements ProfileCreationStore {
  JsonFileProfileStore(this.path);

  final String path;

  static const _version = 1;

  @override
  Future<List<ConnectionProfile>> load() async {
    final Map<String, Object?>? json;
    try {
      json = await readJsonObject(path);
    } on FormatException {
      // jsonDecode включает фрагмент файла в сообщение об ошибке.
      throw const FormatException('Invalid profiles file.');
    }
    if (json == null) {
      return const [];
    }
    if (json['version'] != _version) {
      throw FormatException('Unsupported profiles version in $path.');
    }
    final profiles = json['profiles'];
    if (profiles is! List<Object?>) {
      throw FormatException('Expected a "profiles" list in $path.');
    }
    final decoded = [
      for (final profile in profiles)
        if (profile is Map<String, Object?>)
          _decodeChecked(profile)
        else
          throw FormatException('Expected a profile object in $path.'),
    ];
    _checkIds(decoded);
    return decoded;
  }

  // Старые локальные id могут различаться только регистром. Запрещаем
  // коллизии с удалёнными, сохраняя чтение прежнего формата.
  void _checkIds(List<ConnectionProfile> profiles) {
    final seen = <String>{};
    final remote = <String>{};
    for (final profile in profiles) {
      final key = profile.id.toLowerCase();
      if (!seen.add(key) && (profile.isRemote || remote.contains(key))) {
        throw const FormatException('Ambiguous remote profile id.');
      }
      if (profile.isRemote) remote.add(key);
    }
  }

  @override
  Future<ConnectionProfile> create(ConnectionProfile profile) =>
      _save(profile, createOnly: true);

  @override
  Future<void> save(ConnectionProfile profile) async {
    await _save(profile, createOnly: false);
  }

  Future<ConnectionProfile> _save(
    ConnectionProfile profile, {
    required bool createOnly,
  }) async {
    // Встроенный агент выбирается словом `embedded`, а не записью (D7).
    // Проверка до чтения файла: файл при отказе не меняется.
    if (profile is EmbeddedProfile) {
      throw ArgumentError.value(
        profile.id,
        'profile',
        'an embedded profile is built in and is not saved',
      );
    }
    // `embedded` и `default` — имена встроенного агента (design.md change
    // `add-app-settings-shell`, D21). Проверка тоже до чтения файла. Старая
    // запись `default` в файле остаётся и удаляется только `remove`.
    if (isReservedProfileId(profile.id)) {
      throw ArgumentError.value(
        profile.id,
        'profile',
        'the id is reserved for the built-in agent',
      );
    }
    final profiles = [...await load()];
    final index = profiles.indexWhere((stored) => stored.id == profile.id);
    if (createOnly &&
        profiles.any((p) => p.id.toLowerCase() == profile.id.toLowerCase())) {
      throw const FormatException('Profile id already exists.');
    }
    final previous = index == -1 ? null : profiles[index];
    if (profile.isRemote) {
      // Не доверяем переданному instanceId даже при повторном сохранении
      // прежнего объекта после удаления записи. Метка не меняет назначение.
      final same =
          previous != null &&
          _withInstance(
                profile,
                previous.instanceId,
              ).copyWith(label: previous.label) ==
              previous;
      profile = _withInstance(
        profile,
        same ? previous.instanceId : _newInstance(),
      );
      _validateRemote(profile);
    } else if (profile.instanceId != null) {
      throw const FormatException('Unexpected local profile instance.');
    }
    if (index == -1) {
      profiles.add(profile);
    } else {
      profiles[index] = profile;
    }
    _checkIds(profiles);
    await _write(profiles);
    return profile;
  }

  @override
  Future<bool> remove(String id) async {
    final profiles = await load();
    final kept = [
      for (final profile in profiles)
        if (profile.id != id) profile,
    ];
    if (kept.length == profiles.length) {
      return false;
    }
    await _write(kept);
    return true;
  }

  Future<void> _write(List<ConnectionProfile> profiles) =>
      writeJsonObject(path, {
        'version': _version,
        'profiles': [for (final stored in profiles) _encode(stored)],
      });

  Map<String, Object?> _encode(ConnectionProfile profile) => switch (profile) {
    StdioProfile() => {
      'type': profile.isRemote ? 'remoteStdio' : 'stdio',
      'id': profile.id,
      'label': profile.label,
      'remoteCwd': ?profile.remoteCwd?.value,
      'instanceId': ?profile.instanceId,
      'command': profile.command,
      'args': profile.args,
      'env': profile.env,
      'runInProjectDirectory': profile.runInProjectDirectory,
    },
    WebSocketProfile() => {
      'type': profile.isRemote ? 'remoteWebSocket' : 'webSocket',
      'id': profile.id,
      'label': profile.label,
      'remoteCwd': ?profile.remoteCwd?.value,
      'instanceId': ?profile.instanceId,
      'uri': profile.uri.toString(),
      'tokenRef': ?profile.tokenRef,
    },
    // `save` отклоняет такой профиль раньше (D7): сюда он не доходит.
    EmbeddedProfile() => throw ArgumentError.value(
      profile.id,
      'profile',
      'an embedded profile is not stored',
    ),
  };

  static final _random = Random.secure();
  static final _hex = RegExp(r'^[a-f0-9]{32}$');

  String _newInstance() => List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  ConnectionProfile _withInstance(ConnectionProfile profile, String? id) =>
      switch (profile) {
        StdioProfile() => profile.copyWith(instanceId: id),
        WebSocketProfile() => profile.copyWith(instanceId: id),
        EmbeddedProfile() => throw const FormatException(
          'Cannot store embedded profile.',
        ),
      };

  void _validateRemote(ConnectionProfile profile) {
    if (!isValidProfileId(profile.id) ||
        isReservedProfileId(profile.id) ||
        !_hex.hasMatch(profile.instanceId ?? '') ||
        profile.label.trim().isEmpty) {
      throw const FormatException('Invalid remote profile.');
    }
    switch (profile) {
      case StdioProfile():
        if (profile.runInProjectDirectory || profile.command.trim().isEmpty) {
          throw const FormatException('Invalid remote process.');
        }
      case WebSocketProfile():
        final uri = profile.uri;
        final ref = profile.tokenRef;
        if ((uri.scheme != 'ws' && uri.scheme != 'wss') ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty ||
            (ref != null &&
                ProfileTokenRef.parse(ref) is UnsupportedTokenRef)) {
          throw const FormatException('Invalid remote socket.');
        }
      case EmbeddedProfile():
        throw const FormatException('Invalid remote profile.');
    }
  }

  /// Не передаём хосту содержимое ошибочной записи, включая адрес и токен.
  ConnectionProfile _decodeChecked(Map<String, Object?> json) {
    try {
      final type = json['type'];
      final remote = type == 'remoteStdio' || type == 'remoteWebSocket';
      if (!remote &&
          (json.containsKey('remoteCwd') || json.containsKey('instanceId'))) {
        throw const FormatException();
      }
      if (remote &&
          (type == 'remoteStdio'
              ? json['runInProjectDirectory'] != false
              : json.containsKey('runInProjectDirectory'))) {
        throw const FormatException();
      }
      final cwd = remote ? RemoteCwd.parse(json['remoteCwd'] as String) : null;
      final instance = json['instanceId'] as String?;
      final id = json['id'] as String;
      final label = json['label'] as String;
      final profile = switch (type) {
        'stdio' || 'remoteStdio' => StdioProfile(
          id: id,
          label: label,
          remoteCwd: cwd,
          instanceId: instance,
          command: json['command'] as String,
          args: [
            for (final arg in json['args'] as List<Object?>)
              remote ? arg as String : '$arg',
          ],
          env: {
            for (final MapEntry(:key, :value)
                in (json['env'] as Map<String, Object?>).entries)
              key: remote ? value as String : '$value',
          },
          runInProjectDirectory: json['runInProjectDirectory'] == true,
        ),
        'webSocket' || 'remoteWebSocket' => WebSocketProfile(
          id: id,
          label: label,
          remoteCwd: cwd,
          instanceId: instance,
          uri: Uri.parse(json['uri'] as String),
          tokenRef: json['tokenRef'] as String?,
        ),
        _ => throw const FormatException(),
      };
      if (remote) _validateRemote(profile);
      return profile;
    } on TypeError {
      throw const FormatException('Invalid profile record.');
    } on FormatException {
      throw const FormatException('Invalid profile record.');
    }
  }
}
