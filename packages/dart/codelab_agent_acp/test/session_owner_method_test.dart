import 'package:codelab_agent_acp/src/agent_server.dart' show capMethodForLog;
import 'package:test/test.dart';

void main() {
  // D4. На проводе имена известных методов короче лимита. Проверяем саму
  // границу на символе из двух кодовых единиц UTF-16.
  test('acp.session.not_owned ограничивает method по рунам', () {
    const method = 'session/prompt';
    expect(capMethodForLog(method), method);
    final limit = '${'a' * 63}🧪';
    expect(capMethodForLog(limit), limit);
    expect(capMethodForLog('${limit}x'), limit);
  });
}
