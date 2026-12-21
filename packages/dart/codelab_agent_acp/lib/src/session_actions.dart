import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;

import 'usage_accounting.dart';

/// Имена методов расширения «действия над сессией по id» (design.md change
/// `add-session-management-actions`, D2, D3; `15-Extensibility.md`,
/// «Custom Requests»).
///
/// Почему константы здесь: имена нужны диспетчеру соединения и тестам, а
/// типизированных моделей параметров в `codelab_acp_protocol` расширение не
/// вводит (D2): параметры идут сырым `Map`, как у
/// `_codelab/session/usage/ledger`.
const sessionRenameMethod = '_codelab/session/rename';
const sessionArchiveMethod = '_codelab/session/archive';
const sessionDeleteMethod = '_codelab/session/delete';

/// Ключ согласования в `_meta.codelab` обеих сторон (D3).
const sessionActionsKey = 'sessionActions';

/// Принадлежит ли [method] набору методов `sessionActions`.
bool isSessionActionMethod(String method) =>
    method == sessionRenameMethod ||
    method == sessionArchiveMethod ||
    method == sessionDeleteMethod;

/// Согласие клиента на действия над сессией: `clientCapabilities._meta.codelab.
/// sessionActions` — объект с целым `version: 1` (D3).
///
/// Почему отдельная функция: согласие читают и соединение (маршрутизация
/// методов, `archived` в `session/list`), и мост (кадр `session_info_update`
/// с `archived`), причём из `ClientLink.capabilities` в момент запроса или
/// события, а не при создании: после переподключения объявление может
/// смениться. Правило версии общее — [codelabKeyAgreed]. Требование
/// `sessionPersistence` к агенту соединение проверяет отдельно (D3, D17).
bool sessionActionsConsent(acp.ClientCapabilities capabilities) =>
    codelabKeyAgreed(capabilities.meta, sessionActionsKey);
