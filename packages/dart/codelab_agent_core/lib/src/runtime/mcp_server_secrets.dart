import '../mcp/mcp_connector.dart';
import '../mcp/mcp_server_config.dart';
import '../secrets/secret_lookup.dart';
import '../secrets/secret_resolver.dart';
import '../secrets/secret_template.dart';

/// Замыкание раскрытия `${secret:…}` для коннектора (design.md change
/// `add-config-writer-and-reload`, D11, «Секреты при переподключении»;
/// agent-secrets «Секреты MCP-серверов конфигурации»).
///
/// Почему замыкание, а не раскрытие до `connect`: коннектор зовёт его перед
/// каждой попыткой, в том числе повторной, поэтому после
/// `SecretResolver.invalidate` новая попытка берёт новое значение, а
/// значение не живёт в коннекторе. Сервер, чей секрет не задан или
/// недоступен, не выпадает из списка, а становится `failed` с `lastError`
/// «secret NAME is not set» или «secret NAME cannot be read: BACKEND is
/// unavailable» (без значения) и повторяется по расписанию. Серверы без
/// шаблонов (клиента ACP: `${secret:…}` от клиента — литерал) проходят как
/// есть, и коннектор замыкание для них не зовёт.
///
/// Как использовать: `SessionMcpServers` передаёт замыкание в
/// `McpConnectRequest.expandSecrets`; [resolver] — хранилище хоста, `null` —
/// его нет, и сервер со ссылкой на секрет получает отказ.
McpSecretExpander mcpSecretExpander(SecretResolver? resolver) =>
    (server) async {
      final (expanded, reason) = await _expandServerSecrets(server, resolver);
      if (expanded == null) {
        throw McpSecretsException(reason ?? 'secret cannot be read');
      }
      return expanded;
    };

/// Один сервер: раскрытый конфиг или причина отказа; не бросает.
Future<(McpServerConfig?, String?)> _expandServerSecrets(
  McpServerConfig server,
  SecretResolver? resolver,
) async {
  if (server.secretValues.isEmpty) {
    return (server, null);
  }
  // В ссылку вписан сам секрет (CFG-9, пункт 3): отказ до любого
  // обращения к хранилищу, чтобы значение не ушло в `secrets.lookup` и
  // тексты (design.md change `add-config-literal-secrets-and-migrate`, D4).
  for (final MapEntry(key: field, value: template)
      in server.secretValues.entries) {
    if (template.parts.any((part) => part is UnusableSecretReference)) {
      return (
        null,
        'secret reference mcp.servers[${server.name}].$field looks like a '
            'secret value, not a name; run: codelab secret migrate',
      );
    }
  }
  if (resolver == null) {
    return (null, 'no secret store');
  }
  final values = <String, String>{};
  for (final MapEntry(key: field, value: template)
      in server.secretValues.entries) {
    final purpose = 'mcp.servers[${server.name}].$field';
    final found = <String, String>{};
    for (final name in template.names) {
      switch (await resolver.secret(name, purpose: purpose)) {
        case SecretFound(:final value):
          found[name] = value;
        case SecretMissing():
          return (null, 'secret $name is not set');
        case SecretUnavailable(:final backend):
          return (null, 'secret $name cannot be read: $backend is unavailable');
      }
    }
    values[field] = template.render(found);
  }
  return (server.withSecrets(values), null);
}
