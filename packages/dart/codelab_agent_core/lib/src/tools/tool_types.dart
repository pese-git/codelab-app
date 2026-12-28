/// Уровень опасности инструмента (`agent-core-architecture` §6.2, §7.3).
///
/// Почему отдельный файл: перечисления отсюда нужны режимам разрешений и
/// конфигурации ([ToolTier]), фоновым задачам ([ContentTrust]) и событиям
/// ([ToolKind]), а сам контракт `AgentTool` зависит от них; лист без импортов
/// разрывает этот цикл.
///
/// Как использовать: по умолчанию `exec` (TOOL-5); `network` — адрес выбирает
/// модель (после MVP).
enum ToolTier { read, write, network, exec }

/// Можно ли исполнять вызов параллельно с другими вызовами шага.
enum ToolExecutionMode { parallel, sequential }

/// Вид действия для клиента; значения совпадают с ACP `ToolKind`.
enum ToolKind { read, edit, delete, move, search, execute, think, fetch, other }

/// Доверие к выводу инструмента: недоверенный вывод уходит модели в ограде.
enum ContentTrust { trusted, untrusted }
