/// Выбор источника признака «архивная» для `SessionView.isArchived`.
///
/// Почему: архив — состояние сессии на агенте, если тот подтвердил
/// `_meta.codelab.sessionActions`, и лишь деградирует к client-local
/// `archivedLocal`, когда расширения нет (design.md change
/// `add-session-management-actions`, D4; spec acp-client-kit «Организация
/// сессий клиента», сценарии «Архив на агенте — не клиентский флаг» и «Архив
/// деградирует к client-local без расширения»).
///
/// Для чего: единственная точка этого правила. Слой A всегда передаёт
/// [agentConfirmed] `false`; слой B подключит агентский признак из
/// `session/list` и `session_info_update`, не меняя вызывающего кода.
///
/// Как использовать: [agentFlag] — признак `archived` от агента (`null` —
/// агент его не прислал); при подтверждённом расширении `archivedLocal`
/// игнорируется полностью, чтобы устаревший локальный флаг не прятал сессию,
/// которую другой клиент уже вернул из архива. Не экспортируется барелем.
bool resolveArchived({
  required bool agentConfirmed,
  bool? agentFlag,
  required bool archivedLocal,
}) => agentConfirmed ? (agentFlag ?? false) : archivedLocal;
