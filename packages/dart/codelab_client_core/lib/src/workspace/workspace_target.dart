import '../connection/connection_profile.dart';

/// Граница рабочего пространства для выбора профиля (D4).
///
/// Хост до переключения проверяет, потребуется ли закрыть вкладки и
/// предупредить о несохранённой работе. Два локальных профиля сохраняют
/// прежнюю общую область. Метка подключения не участвует в сравнении.
extension WorkspaceTarget on ConnectionProfile {
  bool sameWorkspaceAs(ConnectionProfile? previous) {
    if (!isRemote) return previous?.isRemote != true;
    if (previous == null || !previous.isRemote) return false;
    return copyWith(label: previous.label) == previous;
  }
}
