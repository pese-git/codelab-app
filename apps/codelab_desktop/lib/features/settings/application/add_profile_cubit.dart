import 'dart:async';

import 'package:codelab_client_acp/codelab_client_acp.dart' show Logger;
import 'package:codelab_client_core/codelab_client_core.dart'
    show
        ConnectionProfile,
        DraftAccepted,
        DraftRejected,
        EnvToken,
        NewSecretToken,
        NoToken,
        ProfileCommitter,
        ProfileDraft,
        ProfileDraftField,
        ProfileDraftIssue,
        ProfileDraftIssueCode,
        ProfileKind,
        ProfileRejected,
        ProfileSaveFailed,
        ProfileSaveFailedReason,
        ProfileSaved,
        ProfileSecretBackend,
        ProfileSecrets,
        ProfileStore,
        SecretText,
        StdioProfile,
        StoredSecretToken,
        WebSocketProfile,
        isValidProfileId,
        ownTokenSecretName,
        selectableProfileTokenSecrets,
        suggestProfileId;
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/language/app_language_cubit.dart' show AppStrings;
import '../../../core/platform/connection_preferences.dart';
import '../../../core/platform/home_path_label.dart';
import '../../../l10n/app_localizations.dart';
import 'add_profile_state.dart';
import 'default_profile_resolver.dart';
import 'profile_view.dart' show profileOrigin;

export 'add_profile_state.dart';

/// Имя переменной токена по умолчанию, как у CLI (D13).
const defaultTokenEnvName = 'CODELAB_AGENT_TOKEN';

/// Все поля формы: «Save» на неполной форме показывает ошибки каждого.
final _allFields = Set<ProfileDraftField>.unmodifiable(
  ProfileDraftField.values,
);

/// Форма «Add connection profile»: черновик и сохранение.
///
/// Почему отдельный Cubit: форма сложная (тип, имя и id, поля stdio или
/// WebSocket, подтверждение, запись), и её состояние — не состояние страницы
/// «Connection» и не `WorkspaceState` (`state-management.md` §63, §64;
/// design.md change `add-app-settings-shell`, D4, D12). Правила черновика
/// (`ProfileDraft`) живут в kit; здесь только их оркестровка и тексты для
/// экрана. Проверки подключения при сохранении нет: профиль проверяет старт
/// агента по «Use» (change `remove-test-connection`, D1, Q3).
///
/// Для чего: единственный источник того, что показывает диалог — [state] —
/// и единственное место, где диалог пишет в `profiles.json` и в
/// `codelab.connection.default_profile`. Текущее подключение окна он не
/// меняет: «Use» — действие строки страницы (D5, D18).
///
/// Как использовать: composition root создаёт Cubit на каждое открытие
/// диалога (`createAddProfileCubit`), диалог зовёт [start], затем методы
/// правки, [save] и [confirmPlaintext]. Закрытие диалога закрывает Cubit.
/// Переменная токена проверяется только на «задана ли» по
/// [environment] — значение не читается, не хранится и не показывается (D13).
/// Токен хранилища секретов (design.md change `add-provider-setup-ui`, D13,
/// D14): «Use stored secret» хранит только имя, «Store a new token» держит
/// значение в `SecretText` до записи и забывает его при закрытии; запись
/// «секрет → профиль» с откатом выполняет `ProfileCommitter`.
/// События журнала — по D17 и D18: без адреса, имени переменной и секрета,
/// значений и текстов исключений.
class AddProfileCubit extends Cubit<AddProfileState> {
  AddProfileCubit({
    required ProfileStore store,
    required Future<ProfileSecrets> Function() openSecrets,
    required ConnectionPreferences preferences,
    required List<ProfileKind> kinds,
    required Map<String, String> environment,
    String? profilesPath,
    Logger? logger,
    required AppStrings strings,
  }) : _strings = strings,
       _store = store,
       _openSecrets = openSecrets,
       _profilesPath = profilesPath,
       _preferences = preferences,
       _environment = environment,
       _logger = logger,
       _kind = _initialKind(kinds),
       _kinds = List.unmodifiable(kinds),
       super(const OpeningSecrets()) {
    // Одна подписка на язык на весь срок жизни Cubit (D5 п. 3, R3): тексты
    // формы — функция «(черновик, язык)», смена языка пересобирает их, а ввод
    // пользователя и состояние автомата не трогает. Отменяется в `close()`.
    _languageSubscription = strings.changes.listen(_handleLanguage);
  }

  final AppStrings _strings;
  late final StreamSubscription<AppLocalizations> _languageSubscription;

  final ProfileStore _store;

  /// Фабрика открытия хранилища секретов: диалог открывает его заново при
  /// каждом показе, чтобы правка `secrets.backend` применялась без
  /// перезапуска (ревью итерации 1, design.md change `add-provider-setup-ui`,
  /// D3). Пока оно открывается, состояние — [OpeningSecrets].
  final Future<ProfileSecrets> Function() _openSecrets;

  /// Хранилище этого диалога: задаётся в [start], до него формы нет.
  late ProfileSecrets _secrets;
  late ProfileCommitter _committer;
  final ConnectionPreferences _preferences;

  /// Окружение app: читается только «задана ли переменная» (D13).
  final Map<String, String> _environment;

  final Logger? _logger;
  final List<ProfileKind> _kinds;
  final String? _profilesPath;

  /// Путь файла профилей для подзаголовка диалога (D20).
  ///
  /// Почему здесь: подсказка «Saved to …» должна называть настоящий файл
  /// (при заданном `CODELAB_HOME` он не `~/.codelab`), а виджет окружения не
  /// читает. Путь из composition root; под `HOME` (или `USERPROFILE`) он
  /// сокращается до `~/…`. Без пути — путь по умолчанию из артборда.
  String get profilesPathLabel {
    final path = _profilesPath;
    if (path == null) {
      return '~/.codelab/profiles.json';
    }
    return homePathLabel(path, _environment);
  }

  /// Тип открытой формы; нужен «Add another» после сохранения.
  ProfileKind _kind;

  /// Id сохранённых профилей: занятость id проверяет `ProfileDraft`.
  List<String> _existingIds = const [];

  /// Всё, что записано за жизнь диалога (M1): «Add another» даёт несколько
  /// профилей, а страница отмечает каждый.
  final _saved = <SavedProfile>[];

  /// Профили, записанные за жизнь диалога, в порядке записи.
  List<SavedProfile> get savedProfiles => List.unmodifiable(_saved);

  /// Комбинация URL и токена, для которой пользователь уже подтвердил
  /// `ws://` перед записью: одно подтверждение на одну комбинацию (решение
  /// пользователя 2026-11-05; `remove-test-connection`, D5 — подтверждения
  /// перед проверкой больше нет). Правка URL или токена сбрасывает его.
  String? _plaintextConfirmed;

  /// Имена хранилища для «Use stored secret»; читаются при открытии формы,
  /// значения не читаются (D14).
  List<String> _secretNames = const [];

  /// Последнее выбранное имя «Use stored secret»: возврат к варианту не
  /// сбрасывает выбор.
  String? _storedChoice;

  /// Имя секрета, который уже лежит в хранилище: ошибка у поля токена от
  /// отказа записи («секрет уже есть»); живёт до следующей правки. Хранится
  /// имя, а не текст: фразу строит `_composeForm` на текущем языке (D5).
  String? _tokenSecretExists;

  /// Загружает id профилей файла для проверки занятости.
  ///
  /// Нечитаемый файл не мешает форме открыться: страница не даёт открыть
  /// диалог при битом файле, а повторная проверка идёт при [save].
  Future<void> start() async {
    final opened = await _openSecrets();
    final ids = await _loadIds() ?? const <String>[];
    if (isClosed || state is! OpeningSecrets) {
      // Поздний результат после закрытия диалога отбрасывается.
      return;
    }
    _secrets = opened;
    _committer = ProfileCommitter(store: _store, secrets: opened);
    _existingIds = ids;
    _secretNames = await _loadSecretNames();
    if (isClosed) {
      return;
    }
    emit(
      Editing(
        _compose(
          draft: ProfileDraft(kind: _initialKind(_kinds)),
          touched: const {},
        ),
      ),
    );
  }

  void selectKind(ProfileKind kind) {
    if (!_kinds.contains(kind) || kind == _kind) {
      return;
    }
    _kind = kind;
    _plaintextConfirmed = null;
    // Токен есть только у WebSocket: при смене типа значение не должно
    // висеть в черновике stdio-профиля (ревью итерации 1).
    _change(
      (form) => form.draft.copyWith(
        kind: kind,
        token: kind == ProfileKind.stdio ? const NoToken() : form.draft.token,
      ),
    );
  }

  void setLabel(String value) => _change((form) {
    final draft = form.draft.copyWith(label: value);
    return form.idEdited ? draft : draft.copyWith(id: suggestProfileId(value));
  }, touch: const {ProfileDraftField.label, ProfileDraftField.id});

  /// Правка id; пустое значение возвращает id, следующий за именем.
  void setId(String value) => _change(
    (form) => value.isEmpty
        ? form.draft.copyWith(id: suggestProfileId(form.draft.label))
        : form.draft.copyWith(id: value),
    idEdited: (form) => value.isNotEmpty,
    touch: const {ProfileDraftField.id},
  );

  void setCommand(String value) => _change(
    (form) => form.draft.copyWith(command: value),
    touch: const {ProfileDraftField.command},
  );

  void setArgs(String value) => _change(
    (form) => form.draft.copyWith(args: value),
    touch: const {ProfileDraftField.args},
  );

  void setRemote(bool enabled) => _change(
    (form) => form.draft.copyWith(
      remoteCwd: enabled ? '' : null,
      runInProjectDirectory: enabled ? false : form.draft.runInProjectDirectory,
    ),
  );

  void setRemoteCwd(String value) => _change(
    (form) => form.draft.copyWith(remoteCwd: value),
    touch: const {ProfileDraftField.remoteCwd},
  );

  void setRunInProject(bool value) =>
      _change((form) => form.draft.copyWith(runInProjectDirectory: value));

  void setEnv(String value) => _change(
    (form) => form.draft.copyWith(env: value),
    touch: const {ProfileDraftField.env},
  );

  // Любая правка URL или токена снимает подтверждение `ws://`: «A → B → A»
  // спрашивает снова (N3).
  void setUrl(String value) {
    _plaintextConfirmed = null;
    _change(
      (form) => form.draft.copyWith(url: value),
      touch: const {ProfileDraftField.url},
    );
  }

  void selectTokenNone() {
    _plaintextConfirmed = null;
    _change(
      (form) => form.draft.copyWith(token: const NoToken()),
      touch: const {ProfileDraftField.token},
    );
  }

  void selectTokenEnv() {
    _plaintextConfirmed = null;
    _change(
      (form) => form.draft.copyWith(token: EnvToken(form.tokenEnvName)),
      touch: const {ProfileDraftField.token},
    );
  }

  /// «Use stored secret»: первое имя хранилища либо прежний выбор. Без имён
  /// вариант недоступен (`storedSecretsHint`), вызов ничего не делает.
  void selectTokenStored() {
    if (_secretNames.isEmpty) {
      return;
    }
    _plaintextConfirmed = null;
    final name = _storedChoice != null && _secretNames.contains(_storedChoice)
        ? _storedChoice!
        : _secretNames.first;
    _change(
      (form) => form.draft.copyWith(token: StoredSecretToken(name)),
      touch: const {ProfileDraftField.token},
    );
  }

  /// Выбор имени в списке «Use stored secret»; неизвестное имя игнорируется.
  void setStoredSecret(String name) {
    if (!_secretNames.contains(name)) {
      return;
    }
    _plaintextConfirmed = null;
    _storedChoice = name;
    _change(
      (form) => form.draft.copyWith(token: StoredSecretToken(name)),
      touch: const {ProfileDraftField.token},
    );
  }

  /// «Store a new token»: пустое значение; предыдущий ввод не возвращается.
  /// В хранилище только для чтения вариант недоступен — вызов ничего не
  /// делает (D3).
  void selectTokenNew() {
    if (_editableForm() == null || !_secrets.backend.writable) {
      return;
    }
    _plaintextConfirmed = null;
    _change(
      (form) =>
          form.draft.copyWith(token: NewSecretToken(const SecretText(''))),
      touch: const {ProfileDraftField.token},
    );
  }

  /// Ввод значения нового токена. Правка сбрасывает подтверждение `ws://`,
  /// даже если значение затем вернули к прежнему (spec app-settings).
  void setNewToken(String value) {
    if (_editableForm()?.draft.token is! NewSecretToken) {
      return;
    }
    _plaintextConfirmed = null;
    _change(
      (form) => form.draft.copyWith(token: NewSecretToken(SecretText(value))),
      touch: const {ProfileDraftField.token},
    );
  }

  void setTokenEnvName(String value) {
    _plaintextConfirmed = null;
    _applyTokenEnvName(value);
  }

  void _applyTokenEnvName(String value) => _change(
    (form) => form.draft.token is EnvToken
        ? form.draft.copyWith(token: EnvToken(value))
        : form.draft,
    tokenEnvName: value,
    touch: const {ProfileDraftField.token},
  );

  void setUseByDefault(bool value) {
    final form = _editableForm();
    if (form == null || value == form.useByDefault) {
      return;
    }
    // Флажок не меняет черновик, поэтому подтверждение `ws://` остаётся.
    emit(
      Editing(
        _compose(
          draft: form.draft,
          useByDefault: value,
          idEdited: form.idEdited,
          tokenEnvName: form.tokenEnvName,
          touched: form.touched,
        ),
      ),
    );
  }

  /// Пользователь покинул поле [field] (потеря фокуса): его ошибка, если
  /// есть, становится видна. Черновик и подтверждение не меняются.
  void touchField(ProfileDraftField field) {
    final current = state;
    if (current is! Editing) {
      return;
    }
    final form = current.form;
    if (form.touched.contains(field)) {
      return;
    }
    emit(
      Editing(
        _compose(
          draft: form.draft,
          useByDefault: form.useByDefault,
          idEdited: form.idEdited,
          tokenEnvName: form.tokenEnvName,
          touched: {...form.touched, field},
        ),
      ),
    );
  }

  /// «Save».
  ///
  /// Только локальная валидация черновика: сети и `PATH` не касается, значение
  /// выбранного секрета не читается (`remove-test-connection`, D4, Q3).
  ///
  /// Правила проверяются заново на свежем списке id: другой процесс (CLI)
  /// мог занять id, пока диалог был открыт (корневой `AGENTS.md` §2, п. 3).
  /// В `Saving` форма переходит синхронно, до чтения файла: второй клик и
  /// правка поля во время чтения не дадут второй записи или другого
  /// черновика (`_editableForm` в `Saving` пуст).
  Future<void> save() async {
    final form = _editableForm();
    if (form == null) {
      return;
    }
    if (!form.canSave) {
      // Пользователь нажал «Save» на неполной форме: показываем ошибки.
      emit(Editing(_recompute(form, touchAll: true)));
      return;
    }
    emit(Saving(form));
    final ids = await _loadIds();
    if (isClosed || state is! Saving) {
      return;
    }
    if (ids == null) {
      _failSave(form, form.draft.id, const FormatException());
      return;
    }
    _existingIds = ids;
    switch (form.draft.toProfile(ids)) {
      case DraftRejected():
        emit(Editing(_recompute(form, touchAll: true)));
      case DraftAccepted(:final warnings):
        if (_plaintextConfirmed != _plaintextKey(form.draft) &&
            warnings.any(
              (issue) => issue.code == ProfileDraftIssueCode.plaintextToRemote,
            )) {
          emit(
            ConfirmingPlaintext(
              form,
              origin: profileOrigin(Uri.parse(form.draft.url.trim())),
              hasToken: _hasToken(form.draft),
            ),
          );
          return;
        }
        await _commit(form);
    }
  }

  /// «Save anyway» после предупреждения о `ws://`.
  ///
  /// Список id читается заново, как в [save]: подтверждение могло висеть
  /// долго, и профиль с тем же id мог появиться в файле (CLI) — перезаписывать
  /// его нельзя (корневой `AGENTS.md` §2, п. 3).
  Future<void> confirmPlaintext() async {
    final current = state;
    if (current is! ConfirmingPlaintext) {
      return;
    }
    final form = current.form;
    _plaintextConfirmed = _plaintextKey(form.draft);
    emit(Saving(form));
    final ids = await _loadIds();
    if (isClosed || state is! Saving) {
      return;
    }
    if (ids == null) {
      _failSave(form, form.draft.id, const FormatException());
      return;
    }
    _existingIds = ids;
    switch (form.draft.toProfile(ids)) {
      case DraftRejected():
        emit(Editing(_recompute(form, touchAll: true)));
      case DraftAccepted():
        await _commit(form);
    }
  }

  /// «Add another»: пустая форма того же типа.
  void addAnother() {
    final current = state;
    if (current is! Saved) {
      return;
    }
    _existingIds = [..._existingIds, current.profileId];
    // Новый профиль — новое подтверждение, даже при том же URL и токене.
    _plaintextConfirmed = null;
    _tokenSecretExists = null;
    emit(
      Editing(
        _compose(
          draft: ProfileDraft(kind: _kind),
          touched: const {},
        ),
      ),
    );
  }

  @override
  Future<void> close() {
    // Отмена подписки отсоединяет слушателя синхронно; будущее `cancel`
    // ждать не нужно, а лишние такты ожидания сдвигают порядок закрытия
    // диалога и перечитывания страницы «Connection».
    unawaited(_languageSubscription.cancel());
    _forgetNewToken();
    return super.close();
  }

  /// Смена языка: пересобирает тексты формы из последнего черновика. Черновик,
  /// выбранное, подтверждение `ws://` и ход записи не меняются (D5 п. 9);
  /// `Saved` и `OpeningSecrets` текста формы не имеют. После `close` и до
  /// первой формы — игнорируется (первая форма берёт актуальный язык).
  void _handleLanguage(AppLocalizations _) {
    if (isClosed) {
      return;
    }
    final current = state;
    switch (current) {
      case Editing(:final form):
        emit(Editing(_recompute(form)));
      case ConfirmingPlaintext(:final form, :final origin, :final hasToken):
        emit(
          ConfirmingPlaintext(
            _recompute(form),
            origin: origin,
            hasToken: hasToken,
          ),
        );
      case Saving(:final form):
        emit(Saving(_recompute(form)));
      case SaveFailed(:final form, :final failure):
        emit(SaveFailed(_recompute(form), failure: failure));
      case OpeningSecrets() || Saved():
        break;
    }
  }

  /// Черновик забывает значение нового токена при закрытии диалога (D13):
  /// состояние Cubit-а иначе хранило бы `SecretText` до сборки мусора.
  void _forgetNewToken() {
    final current = state;
    if (isClosed || current is! AddProfileInProgress) {
      return;
    }
    final form = current.form;
    if (form.draft.token is! NewSecretToken) {
      return;
    }
    final cleared = _compose(
      draft: form.draft.copyWith(token: NewSecretToken(const SecretText(''))),
      useByDefault: form.useByDefault,
      idEdited: form.idEdited,
      tokenEnvName: form.tokenEnvName,
      touched: form.touched,
    );
    // Запись идёт и после закрытия: значение уже у `ProfileCommitter`, а в
    // состоянии `Saving` оно забывается так же, как в `Editing`.
    if (current is Saving) {
      emit(Saving(cleared));
      return;
    }
    emit(Editing(cleared));
  }

  /// Правка поля: снимает ошибку отказа записи у поля токена.
  void _change(
    ProfileDraft Function(AddProfileForm form) edit, {
    bool Function(AddProfileForm form)? idEdited,
    String? tokenEnvName,
    Set<ProfileDraftField> touch = const {},
  }) {
    final form = _editableForm();
    if (form == null) {
      return;
    }
    // Любая правка снимает ошибку отказа записи у поля токена.
    _tokenSecretExists = null;
    emit(
      Editing(
        _compose(
          draft: edit(form),
          useByDefault: form.useByDefault,
          idEdited: idEdited?.call(form) ?? form.idEdited,
          tokenEnvName: tokenEnvName ?? form.tokenEnvName,
          touched: {...form.touched, ...touch},
        ),
      ),
    );
  }

  /// Форма, которую можно править: все состояния, кроме записи и итога.
  AddProfileForm? _editableForm() => switch (state) {
    OpeningSecrets() || Saving() || Saved() => null,
    AddProfileInProgress(:final form) => form,
  };

  /// Запись через `ProfileCommitter`: секрет (если «Store a new token»),
  /// затем профиль; отказ профиля откатывает созданный секрет (D13).
  Future<void> _commit(AddProfileForm form) async {
    // `save` и `confirmPlaintext` уже перевели форму в `Saving`.
    if (state is! Saving) {
      emit(Saving(form));
    }
    final draftId = form.draft.id.trim();
    final newToken = form.draft.token is NewSecretToken;
    final result = await _committer.save(form.draft);
    if (isClosed) {
      // Профиль мог записаться уже после закрытия диалога: страница отметит
      // его по `savedProfiles` (M1).
      if (result is ProfileSaved) {
        _saved.add((profileId: result.profile.id));
      }
      return;
    }
    switch (result) {
      case ProfileSaved(:final profile):
        await _afterSaved(form, profile, newToken: newToken);
      case ProfileRejected(:final issues):
        // Id мог занять другой процесс (CLI) или секрет с таким именем уже
        // лежит в хранилище: ничего не записано, форма остаётся с ошибкой.
        final ids = await _loadIds();
        if (isClosed) {
          return;
        }
        if (ids != null) {
          _existingIds = ids;
        }
        final exists = issues.any(
          (issue) => issue.code == ProfileDraftIssueCode.tokenSecretExists,
        );
        if (exists) {
          _tokenSecretExists = ownTokenSecretName(draftId);
        }
        emit(Editing(_recompute(form, touchAll: true)));
      case ProfileSaveFailed():
        _failCommit(form, draftId, result, newToken: newToken);
    }
  }

  /// Профиль записан: ключ умолчания, журнал и экран «Profile saved».
  Future<void> _afterSaved(
    AddProfileForm form,
    ConnectionProfile profile, {
    required bool newToken,
  }) async {
    // Секрет создан этим сохранением, только если профиль ссылается на
    // собственное имя `codelab/profiles/<id>/token` и выбран «Store a new
    // token»: «Use stored secret» с тем же именем секрета не создаёт.
    final created =
        newToken &&
        profile is WebSocketProfile &&
        profile.tokenRef == 'secret:${ownTokenSecretName(profile.id)}';
    if (created) {
      _logger?.info(
        'connection_profile.token_stored',
        context: {'profile_id': profile.id, 'backend': _secrets.backend.id},
      );
    }
    var defaulted = false;
    if (form.useByDefault) {
      try {
        await _preferences.saveDefaultProfileId(defaultProfileKey(profile));
        defaulted = true;
        _logger?.info(
          'connection_profile.default_changed',
          context: {'profile_id': profile.id},
        );
      } on Object catch (error) {
        // Профиль уже записан: повторять «Save» нельзя (id занят), поэтому
        // экран «Profile saved» не обещает умолчание.
        _logger?.warning(
          'connection_profile.save_failed',
          context: {
            'profile_id': profile.id,
            'error_type': error.runtimeType.toString(),
            'stage': 'default',
          },
        );
      }
    }
    _logger?.info(
      'connection_profile.saved',
      context: {
        'profile_id': profile.id,
        'type': _typeOf(profile),
        'token': _tokenKindOf(profile),
      },
    );
    // Профиль записан, даже если диалог уже закрыт: страница отметит его по
    // `savedProfiles` (M1).
    _saved.add((profileId: profile.id));
    if (isClosed) {
      return;
    }
    emit(
      Saved(
        profileId: profile.id,
        label: profile.label,
        useByDefault: defaulted,
      ),
    );
  }

  /// Отказ записи: тексты без значения токена и без `toString()` исключения,
  /// в журнале — только имя типа (D17, D18).
  void _failCommit(
    AddProfileForm form,
    String profileId,
    ProfileSaveFailed failure, {
    required bool newToken,
  }) {
    final orphan = failure.orphanedSecret;
    final String errorType;
    final AddProfileFailure outcome;
    switch (failure.reason) {
      case ProfileSaveFailedReason.secretReadOnly:
        errorType = 'SecretReadOnly';
        // Причина — текст бэкенда, его показываем как есть; без неё текст
        // даёт app (`ProfileSaveFailed.storeReason`, D6). Сравнивать
        // `message` с запасной строкой ядра нельзя (D5, п. 5).
        outcome = SecretStoreReadOnlyFailure(failure.storeReason);
      case ProfileSaveFailedReason.secretWrite:
        errorType = failure.errorType ?? 'SecretWriteFailed';
        outcome = const SecretWriteFailed();
      case ProfileSaveFailedReason.profileWrite:
        errorType = failure.errorType ?? 'ProfileSaveFailed';
        outcome = orphan == null
            ? const ProfileWriteFailed()
            : OrphanedTokenFailure(
                backendId: _secrets.backend.id,
                secretName: orphan,
              );
        if (newToken) {
          if (orphan == null) {
            _logger?.warning(
              'connection_profile.token_rollback',
              context: {
                'profile_id': profileId,
                'backend': _secrets.backend.id,
              },
            );
          } else {
            _logger?.warning(
              'connection_profile.token_rollback_failed',
              context: {
                'profile_id': profileId,
                'backend': _secrets.backend.id,
                'error_type': 'SecretDeleteFailed',
              },
            );
          }
        }
    }
    _logger?.warning(
      'connection_profile.save_failed',
      context: {
        'profile_id': profileId,
        'error_type': errorType,
        // Сбой записи самого профиля; сбой ключа умолчания — `default` (D17).
        'stage': 'profile',
      },
    );
    emit(SaveFailed(form, failure: outcome));
  }

  void _failSave(AddProfileForm form, String profileId, Object error) {
    _logger?.warning(
      'connection_profile.save_failed',
      context: {
        'profile_id': profileId,
        'error_type': error.runtimeType.toString(),
        // Сбой записи самого профиля; сбой ключа умолчания — `default` (D17).
        'stage': 'profile',
      },
    );
    emit(SaveFailed(form, failure: const ProfileWriteFailed()));
  }

  /// Имена хранилища для «Use stored secret»; нечитаемое хранилище — пусто
  /// (вариант неактивен). Текст ошибки не показывается и не пишется: он мог
  /// бы цитировать значение.
  Future<List<String>> _loadSecretNames() async {
    try {
      return selectableProfileTokenSecrets(await _secrets.names());
    } on Object {
      return const [];
    }
  }

  Future<List<String>?> _loadIds() async {
    try {
      return [for (final profile in await _store.load()) profile.id];
    } on Object {
      return null;
    }
  }

  AddProfileForm _recompute(AddProfileForm form, {bool touchAll = false}) =>
      _compose(
        draft: form.draft,
        useByDefault: form.useByDefault,
        idEdited: form.idEdited,
        tokenEnvName: form.tokenEnvName,
        touched: touchAll ? _allFields : form.touched,
      );

  /// Собирает форму; имена хранилища, бэкенд и ошибка у поля токена берутся
  /// из полей Cubit-а, чтобы вызовы не передавали их каждый раз.
  AddProfileForm _compose({
    required ProfileDraft draft,
    bool useByDefault = false,
    bool idEdited = false,
    String tokenEnvName = defaultTokenEnvName,
    required Set<ProfileDraftField> touched,
  }) => _composeForm(
    existingIds: _existingIds,
    environment: _environment,
    kinds: _kinds,
    secretNames: _secretNames,
    backend: _secrets.backend,
    l10n: _strings.current,
    tokenSecretExists: _tokenSecretExists,
    draft: draft,
    useByDefault: useByDefault,
    idEdited: idEdited,
    tokenEnvName: tokenEnvName,
    touched: touched,
  );

  /// Ключ комбинации URL и токена. Значение нового токена в него не входит:
  /// его правка сбрасывает подтверждение явно (`setNewToken`), а имя секрета и
  /// переменной различает ключ.
  static String _plaintextKey(ProfileDraft draft) {
    final token = draft.token;
    final part = switch (token) {
      EnvToken(:final name) => 'env:$name',
      StoredSecretToken(:final name) => 'secret:$name',
      NewSecretToken() => 'new',
      _ => 'none',
    };
    return '${draft.url.trim()}|$part';
  }

  /// Выбран любой вариант токена, кроме «No token» (правила `ws://`, D14).
  static bool _hasToken(ProfileDraft draft) =>
      draft.token is EnvToken ||
      draft.token is StoredSecretToken ||
      draft.token is NewSecretToken;

  /// Вид токена профиля для события `connection_profile.saved` (D18).
  static String _tokenKindOf(ConnectionProfile profile) {
    final ref = profile is WebSocketProfile ? profile.tokenRef : null;
    if (ref == null) {
      return 'none';
    }
    return ref.startsWith('secret:') ? 'secret' : 'env';
  }

  /// Первый доступный тип; на десктопе — stdio, без stdio-резолвера —
  /// WebSocket (SETUP-22).
  static ProfileKind _initialKind(List<ProfileKind> kinds) =>
      kinds.contains(ProfileKind.stdio)
      ? ProfileKind.stdio
      : (kinds.isEmpty ? ProfileKind.webSocket : kinds.first);

  static String _typeOf(ConnectionProfile profile) => switch (profile) {
    StdioProfile() => 'stdio',
    WebSocketProfile() => 'websocket',
    _ => 'other',
  };
}

/// Собирает форму: черновик плюс вычисленные тексты и доступность действий.
///
/// Почему функция, а не метод: начальное состояние Cubit-а нужно в
/// `super(...)`, где экземпляра ещё нет.
///
/// Все тексты формы — функция «(черновик, язык)»: [l10n] — каталог текущего
/// языка, строка не кэшируется и пересобирается при смене языка (D5).
/// [tokenSecretExists] — имя секрета, на который отказала запись (тип, а не
/// текст).
AddProfileForm _composeForm({
  required List<String> existingIds,
  required Map<String, String> environment,
  required List<ProfileKind> kinds,
  required List<String> secretNames,
  required ProfileSecretBackend backend,
  required AppLocalizations l10n,
  String? tokenSecretExists,
  required ProfileDraft draft,
  bool useByDefault = false,
  bool idEdited = false,
  String tokenEnvName = defaultTokenEnvName,
  required Set<ProfileDraftField> touched,
}) {
  final issues = draft.validate(existingIds);
  final blocking = [
    for (final issue in issues)
      if (!issue.isWarning) issue,
  ];
  final token = draft.token;
  final tokenName = token is EnvToken && _isVariableName(token.name)
      ? token.name
      : null;
  final unset = tokenName != null && (environment[tokenName] ?? '').isEmpty;
  final errorTexts = {
    for (final entry in _errorTexts(draft, blocking, l10n).entries)
      // Ошибка поля видна, только когда пользователь его трогал: ввод,
      // потеря фокуса или «Save» (UX по ручному прогону).
      if (touched.contains(entry.key)) entry.key: entry.value,
  };
  final ownName = isValidProfileId(draft.id.trim())
      ? ownTokenSecretName(draft.id.trim())
      : 'codelab/profiles/<id>/token';
  return AddProfileForm(
    draft: draft,
    kinds: kinds,
    useByDefault: useByDefault,
    idEdited: idEdited,
    tokenEnvName: tokenEnvName,
    secretNames: secretNames,
    storedSecretsHint: secretNames.isEmpty
        ? l10n.addProfileStoredSecretsHint(backend.id)
        : null,
    newTokenAvailable: backend.writable,
    // Первая фраза — текст приложения (переводится); причина бэкенда
    // (`unavailableReason`) — текст хранилища без типа, как есть (D6, D7),
    // отдельным полем под ней.
    newTokenHint: backend.writable
        ? l10n.addProfileNewTokenHint(ownName, backend.id)
        : l10n.addProfileSecretStoreReadOnly(backend.id),
    newTokenDetail: backend.writable ? null : backend.unavailableReason,
    touched: touched,
    errors: {
      ...errorTexts,
      // Отказ записи («секрет уже есть») важнее общей ошибки поля токена.
      if (tokenSecretExists != null)
        ProfileDraftField.token: l10n.addProfileErrorTokenSecretExists(
          tokenSecretExists,
          backend.id,
        ),
    },
    warning: issues.any((i) => i.isWarning)
        ? (token is EnvToken ||
                  token is StoredSecretToken ||
                  token is NewSecretToken
              ? l10n.addProfileWarningTokenPlaintext
              : l10n.addProfileWarningTrafficPlaintext)
        : null,
    tokenNotice: unset ? l10n.tokenEnvNotSet(tokenName) : null,
    canSave: blocking.isEmpty,
  );
}

Map<ProfileDraftField, String> _errorTexts(
  ProfileDraft draft,
  List<ProfileDraftIssue> blocking,
  AppLocalizations l10n,
) {
  final labelEmpty = blocking.any(
    (i) => i.code == ProfileDraftIssueCode.labelEmpty,
  );
  final out = <ProfileDraftField, String>{};
  for (final issue in blocking) {
    // Пустое имя уже объяснено у поля имени: «id пуст» было бы вторым
    // сообщением об одном и том же.
    if (issue.code == ProfileDraftIssueCode.idEmpty && labelEmpty) {
      continue;
    }
    out.putIfAbsent(issue.field, () => _textOf(issue, draft, l10n));
  }
  return out;
}

/// Тексты полей по [ProfileDraftIssueCode]: макет `AddProfile` и spec
/// app-settings; `message` ядра — английский текст по умолчанию для CLI, app
/// его не разбирает и не показывает (D5, п. 5; D6). Значения `env` и токена в
/// них нет (SETUP-19). У `tokenSecretNameInvalid` два места: id профиля
/// (поле `id`) и имя выбранного секрета (поле `token`).
String _textOf(
  ProfileDraftIssue issue,
  ProfileDraft draft,
  AppLocalizations l10n,
) => switch (issue.code) {
  ProfileDraftIssueCode.remoteCwdInvalid ||
  ProfileDraftIssueCode.remoteCwdConflict => l10n.addProfileRemoteError,
  ProfileDraftIssueCode.labelEmpty => l10n.addProfileErrorLabelEmpty,
  ProfileDraftIssueCode.idEmpty => l10n.addProfileErrorIdEmpty,
  ProfileDraftIssueCode.idReserved => l10n.addProfileErrorIdReserved(
    draft.id.toLowerCase(),
  ),
  ProfileDraftIssueCode.idTaken => l10n.addProfileErrorIdTaken(
    draft.id.toLowerCase(),
  ),
  ProfileDraftIssueCode.idInvalid => l10n.addProfileErrorIdInvalid,
  ProfileDraftIssueCode.commandEmpty => l10n.addProfileErrorCommandEmpty,
  ProfileDraftIssueCode.argsInvalid => l10n.addProfileErrorArgsInvalid,
  ProfileDraftIssueCode.envSecretLike => l10n.addProfileErrorEnvSecretLike(
    issue.subject ?? '',
    r'${secret:…}',
  ),
  ProfileDraftIssueCode.urlInvalid => l10n.addProfileErrorUrlInvalid,
  ProfileDraftIssueCode.urlUserInfo => l10n.addProfileErrorUrlUserInfo,
  ProfileDraftIssueCode.tokenEnvNameInvalid =>
    l10n.addProfileErrorTokenEnvNameInvalid,
  ProfileDraftIssueCode.tokenSecretNameInvalid =>
    issue.field == ProfileDraftField.id
        ? l10n.addProfileErrorTokenSecretIdInvalid
        : l10n.addProfileErrorTokenSecretNameInvalid,
  ProfileDraftIssueCode.tokenSecretEmpty =>
    l10n.addProfileErrorTokenSecretEmpty,
  // Эти два кода не блокируют `validate`: `tokenSecretExists` выдаёт
  // `ProfileCommitter` (его текст строит `_composeForm` из имени секрета),
  // `plaintextToRemote` — предупреждение под URL (`warning`). Сюда они не
  // попадают: `_errorTexts` получает только блокирующие проблемы.
  ProfileDraftIssueCode.tokenSecretExists ||
  ProfileDraftIssueCode.plaintextToRemote => throw StateError(
    'Код ${issue.code.name} не блокирует форму и не имеет текста поля',
  ),
};

bool _isVariableName(String name) =>
    RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name);
