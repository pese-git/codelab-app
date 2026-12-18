// add-client-remote-workspace, D1–D2. Путь принадлежит другой машине.
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

import '../support/profile_fakes.dart';

const _draft = ProfileDraft(
  kind: ProfileKind.webSocket,
  id: 'dev',
  label: 'Dev',
  url: 'wss://dev.example',
  remoteCwd: '/srv/work',
);

void main() {
  test('remote paths retain spelling and compare only allowed variants', () {
    final posix = RemoteCwd.parse('/srv/Проект A ');
    expect(posix.value, '/srv/Проект A ');
    expect(posix.matches('/srv/Проект A /'), isTrue);
    expect(posix.matches('/srv/Проект A'), isFalse);
    expect(posix.matches('/srv//Проект A '), isFalse);
    final drive = RemoteCwd.parse(r'd:\Dev\東京/');
    expect(drive.value, r'd:\Dev\東京/');
    expect(drive.matches('D:/Dev/東京'), isTrue);
    expect(drive.matches('D:/dev/東京'), isFalse);
    expect(drive.matches('D:/Dev/./東京'), isFalse);
    expect(drive, RemoteCwd.parse(drive.value));
  });

  test('invalid remote folders cannot fall back to local mode', () {
    for (final input in [
      '',
      'a/b',
      '~/code',
      'C:project',
      '/',
      '///',
      'D:/',
      r'D:\\',
      r'\\server\share',
      '//server/share',
      r'\\?\C:\project',
      r'\\.\pipe',
      '/srv/./project',
      '/srv/..',
      r'D:\project/../other',
      '/srv/\nproject',
      '/srv/\x00',
      '/srv/\x7f',
    ]) {
      expect(() => RemoteCwd.parse(input), throwsFormatException);
      final draft = _draft.copyWith(remoteCwd: input);
      expect(draft.toProfile(const []), isA<DraftRejected>());
      expect(
        draft.validate(const []).single.field,
        ProfileDraftField.remoteCwd,
      );
    }
  });

  test('the same WebSocket endpoint supports local and remote modes', () {
    final remote = (_draft.toProfile(const []) as DraftAccepted).profile;
    final local =
        (_draft.copyWith(remoteCwd: null).toProfile(const []) as DraftAccepted)
            .profile;
    expect(remote.isRemote, isTrue);
    expect(remote.remoteCwd?.value, '/srv/work');
    expect(local.isRemote, isFalse);
    expect(local.remoteCwd, isNull);
    expect(
      local,
      WebSocketProfile(
        id: 'dev',
        label: 'Dev',
        uri: Uri.parse('wss://dev.example'),
      ),
    );
    const embedded = EmbeddedProfile(
      id: 'embedded',
      label: 'Embedded',
      hostProfile: 'embedded-cli',
    );
    expect(embedded.isRemote, isFalse);
  });

  test('remote stdio forbids launching in the local project', () {
    const ssh = ProfileDraft(
      kind: ProfileKind.stdio,
      command: 'ssh',
      args: '-T dev',
      id: 'dev',
      label: 'Dev',
      runInProjectDirectory: true,
      remoteCwd: 'C:/code',
    );
    expect(ssh.toProfile(const []), isA<DraftRejected>());
    final valid = ssh.copyWith(runInProjectDirectory: false);
    final profile = (valid.toProfile(const []) as DraftAccepted).profile;
    expect(profile.remoteCwd?.value, 'C:/code');
    expect((profile as StdioProfile).args, ['-T', 'dev']);
  });

  test(
    'invalid remote folder blocks secrets and failed save rolls back',
    () async {
      final log = CallLog();
      final store = FakeProfileStore(log: log)..failSave = StateError('disk');
      final secrets = FakeProfileSecrets(log: log);
      final committer = ProfileCommitter(store: store, secrets: secrets);
      final draft = _draft.copyWith(
        token: const NewSecretToken(SecretText('fixture')),
      );
      expect(
        await committer.save(draft.copyWith(remoteCwd: '/')),
        isA<ProfileRejected>(),
      );
      expect(log.entries.where((e) => e.startsWith('secret.')), isEmpty);
      expect(await committer.save(draft), isA<ProfileSaveFailed>());
      expect(log.entries.where((e) => e.startsWith('secret.')), [
        'secret.store:codelab/profiles/dev/token',
        'secret.delete:codelab/profiles/dev/token',
      ]);
      expect(secrets.values.isEmpty, isTrue);
      expect(store.profiles, isEmpty);
    },
  );
}
