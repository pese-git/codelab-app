/// Идентификатор сессии агента.
///
/// Почему отдельный файл: id нужен и событиям хода, и модели субагентов, а
/// события сами ссылаются на субагентов; общий лист без импортов не даёт
/// циклу `agent_events → subagent_model → agent_events` появиться.
///
/// Как использовать: внешний код берёт тип из барреля; `agent_events.dart`
/// его повторно экспортирует.
extension type const SessionId(String value) {}

/// Идентификатор хода внутри сессии: связывает `TurnStarted`, шаги и
/// `TurnEnded` одного хода.
extension type const TurnId(String value) {}
