import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

import '../domain/domain_models.dart';
import '../domain/fs_access.dart';
import 'client_request_host.dart';

/// Что [FsRequestHandler] берёт у ядра клиента сверх [ClientRequestHost].
///
/// Почему порты читаются через ядро: на удалённом рабочем месте файлов у
/// клиента нет, и ядро убирает порты на время такого соединения (D3 change
/// `add-client-remote-workspace`). Объявление в `initialize` и ответ на запрос
/// обязаны опираться на одно решение.
abstract interface class FsRequestHost implements ClientRequestHost {
  /// Порт чтения; `null` — `fs/read_text_file` не поддерживается.
  TextFileReader? get reader;

  /// Порт записи; `null` — `fs/write_text_file` не поддерживается.
  TextFileWriter? get writer;
}

/// Ответы на запросы агента `fs/read_text_file` и `fs/write_text_file`.
///
/// Почему: правила файловых запросов (рабочая папка, коды ошибок, диагностика)
/// не связаны с сессиями и ходами и терялись внутри `AcpClientApplication`.
///
/// Для чего: единственное место, где путь агента проверяется рабочей папкой
/// сессии до обращения к порту. Одобрения здесь нет: для `fs/*` его заменяет
/// эта проверка (`AGENTS.md` §10; change `add-acp-fs-client-support`,
/// Decision 1).
///
/// Как использовать: создаёт и держит `AcpClientApplication`, методы `handle*`
/// вызываются на входящий запрос. Ожидаемые ошибки уходят агенту ответом.
/// Состояния нет, закрывать нечего. Класс внутренний, баррель пакета его не
/// экспортирует.
final class FsRequestHandler {
  const FsRequestHandler({required FsRequestHost host}) : _host = host;

  final FsRequestHost _host;

  /// Обрабатывает входящий `fs/read_text_file`.
  ///
  /// Поколение и эпоха потерь запоминаются до первого `await`: если соединение
  /// сменится или оборвётся за время чтения, ответ не отправляется
  /// ([ClientRequestHost.sendResponse]). Запрос, дошедший уже после обрыва,
  /// отбрасывается до разбора параметров ([ClientRequestHost.isConnectionDead]).
  Future<void> handleRead(JsonRpcRequest request) async {
    final generation = _host.generation;
    final lossEpoch = _host.connectionLossEpoch;
    // Кадр дошёл уже после обрыва: читать и отвечать некому. `fs_request`, а не
    // `fs_response`: по журналу видно, что к файлу не обращались.
    if (_host.isConnectionDead) {
      _host.logStaleEvent(
        'fs_request',
        generation,
        method: fsReadTextFileMethod,
        requestId: request.id,
        reason: 'connection_lost',
      );
      return;
    }
    final reader = _host.reader;
    if (reader == null) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsReadTextFileMethod,
        error: const AcpProtocolError.internalError(
          'fs/read_text_file is not supported by this client.',
        ),
      );
      return;
    }

    try {
      final readRequest =
          decodeAcpRequestParams(request) as ReadTextFileRequest;
      final cwd = _host.sessionCwd(readRequest.sessionId);
      if (cwd == null) {
        await _host.sendError(
          request.id,
          generation: generation,
          lossEpoch: lossEpoch,
          method: fsReadTextFileMethod,
          error: AcpProtocolError.invalidAcpParams(
            method: fsReadTextFileMethod,
            message: 'Unknown session "${readRequest.sessionId.value}".',
          ),
        );
        return;
      }

      final resolvedPath = resolveWithinWorkingDirectory(
        path: readRequest.path,
        workingDirectory: cwd,
      );
      final content = await reader.readText(
        path: resolvedPath,
        line: readRequest.line,
        limit: readRequest.limit,
      );
      await _host.sendResponse(
        generation,
        fsReadTextFileMethod,
        encodeAcpResponse(
          id: request.id,
          method: fsReadTextFileMethod,
          result: ReadTextFileResponse(content: content),
        ),
        lossEpoch: lossEpoch,
      );
    } on PathOutsideWorkingDirectoryFailure catch (error) {
      _host.recordDiagnostic(
        message: 'Rejected fs/read_text_file outside working directory.',
        severity: DiagnosticSeverity.warning,
        source: 'application.fs',
        context: {'requestId': request.id.toJsonValue()},
      );
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsReadTextFileMethod,
        error: AcpProtocolError.invalidAcpParams(
          method: fsReadTextFileMethod,
          message: error.toString(),
        ),
      );
    } on FsNotFoundFailure catch (error) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsReadTextFileMethod,
        error: AcpProtocolError.resourceNotFound('$error'),
      );
    } on FsIoFailure catch (error) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsReadTextFileMethod,
        error: AcpProtocolError.internalError(error.message),
      );
    } on Object catch (error) {
      _host.recordDiagnostic(
        message: 'Failed to handle ACP fs/read_text_file request.',
        severity: DiagnosticSeverity.error,
        source: 'application.fs',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsReadTextFileMethod,
        error: AcpProtocolError.internalError('Failed to read file: $error'),
      );
    }
  }

  /// Обрабатывает входящий `fs/write_text_file` по тем же правилам, что
  /// [handleRead].
  ///
  /// Начатая запись при обрыве не прерывается: у порта нет отмены, а файл мог
  /// бы остаться неполным. Успешная запись остаётся в диагностике без пути и
  /// содержимого.
  Future<void> handleWrite(JsonRpcRequest request) async {
    final generation = _host.generation;
    final lossEpoch = _host.connectionLossEpoch;
    // Кадр дошёл уже после обрыва: файл нельзя менять по запросу соединения,
    // которого нет (см. [handleRead]).
    if (_host.isConnectionDead) {
      _host.logStaleEvent(
        'fs_request',
        generation,
        method: fsWriteTextFileMethod,
        requestId: request.id,
        reason: 'connection_lost',
      );
      return;
    }
    final writer = _host.writer;
    if (writer == null) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsWriteTextFileMethod,
        error: const AcpProtocolError.internalError(
          'fs/write_text_file is not supported by this client.',
        ),
      );
      return;
    }

    try {
      final writeRequest =
          decodeAcpRequestParams(request) as WriteTextFileRequest;
      final cwd = _host.sessionCwd(writeRequest.sessionId);
      if (cwd == null) {
        await _host.sendError(
          request.id,
          generation: generation,
          lossEpoch: lossEpoch,
          method: fsWriteTextFileMethod,
          error: AcpProtocolError.invalidAcpParams(
            method: fsWriteTextFileMethod,
            message: 'Unknown session "${writeRequest.sessionId.value}".',
          ),
        );
        return;
      }

      final resolvedPath = resolveWithinWorkingDirectory(
        path: writeRequest.path,
        workingDirectory: cwd,
      );
      await writer.writeText(path: resolvedPath, content: writeRequest.content);
      _host.recordDiagnostic(
        message: 'Wrote file via fs/write_text_file.',
        severity: DiagnosticSeverity.info,
        source: 'application.fs',
        context: {
          'sessionId': writeRequest.sessionId.value,
          'requestId': request.id.toJsonValue(),
        },
      );
      await _host.sendResponse(
        generation,
        fsWriteTextFileMethod,
        encodeAcpResponse(
          id: request.id,
          method: fsWriteTextFileMethod,
          result: const WriteTextFileResponse(),
        ),
        lossEpoch: lossEpoch,
      );
    } on PathOutsideWorkingDirectoryFailure catch (error) {
      _host.recordDiagnostic(
        message: 'Rejected fs/write_text_file outside working directory.',
        severity: DiagnosticSeverity.warning,
        source: 'application.fs',
        context: {'requestId': request.id.toJsonValue()},
      );
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsWriteTextFileMethod,
        error: AcpProtocolError.invalidAcpParams(
          method: fsWriteTextFileMethod,
          message: error.toString(),
        ),
      );
    } on FsIoFailure catch (error) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsWriteTextFileMethod,
        error: AcpProtocolError.internalError(error.message),
      );
    } on Object catch (error) {
      _host.recordDiagnostic(
        message: 'Failed to handle ACP fs/write_text_file request.',
        severity: DiagnosticSeverity.error,
        source: 'application.fs',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsWriteTextFileMethod,
        error: AcpProtocolError.internalError('Failed to write file: $error'),
      );
    }
  }
}
