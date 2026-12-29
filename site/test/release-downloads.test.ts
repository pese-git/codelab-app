import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, expect, it, vi } from 'vitest';
import { loadReleaseDownloads, validateRelease } from '../src/lib/release-downloads';
import { fetchRelease } from '../scripts/prepare-downloads';

// Независимый набор имён D3. Ошибка генератора не должна менять эталон.
function fixture(version = '0.1.1') {
  const names = [
    'CodeLab-0.1.1-macos-universal.dmg',
    'codelab-app_0.1.1_amd64.deb',
    'codelab-app-0.1.1-linux-x64.tar.gz',
    'codelab-app-0.1.1-windows-arm64.zip',
    'codelab-app-0.1.1-windows-x64.zip',
    'codelab-cli-0.1.1-windows-arm64.zip',
    'codelab-cli-0.1.1-windows-x64.zip',
    'codelab-0.1.1-linux-x64',
    'codelab-0.1.1-linux-arm64',
    'codelab-0.1.1-macos-arm64',
    'codelab-agent-0.1.1-linux-x64',
    'codelab-agent-0.1.1-linux-arm64',
    'codelab-agent-0.1.1-macos-arm64',
    'SHA256SUMS',
  ];
  const tag = 'v' + version;
  return {
    tag_name: tag, draft: false, prerelease: version !== '1.0.0',
    published_at: '2026-12-21T13:22:12Z',
    body: 'Текст новости\r\nРежим подписи macOS: signed\r\nРежим подписи Windows: unsigned',
    assets: names.map((template) => {
      const name = template.replace('0.1.1', version);
      return {
        name, state: 'uploaded', size: 42,
        browser_download_url: 'https://github.com/pese-git/codelab-app/releases/download/' + tag + '/' + name,
      };
    }),
  };
}

afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  vi.useRealTimers();
});

it('обычная сборка не запрашивает API и предлагает 13 уникальных файлов v0.1.1', () => {
  const fetch = vi.fn();
  vi.stubGlobal('fetch', fetch);
  vi.stubEnv('SITE_RELEASE_TAG', undefined);
  vi.stubEnv('SITE_RELEASE_FILE', undefined);
  expect(loadReleaseDownloads([])).toBeNull();
  const data = loadReleaseDownloads(['0.1.1'])!;
  expect(fetch).not.toHaveBeenCalled();
  expect(data).toMatchObject({ tag: 'v0.1.1', prerelease: true, windows: 'unsigned', macos: 'unsigned' });
  expect(new Set([...data.files.map(f => f.url), data.checksumsUrl]))
    .toEqual(new Set(fixture().assets.map(a => a.browser_download_url)));
  for (const arch of ['arm64', 'x64']) {
    const agent = data.files.find(f => f.arch === arch && f.os === 'windows' && f.product === 'agent');
    expect(agent?.name).toBe('codelab-cli-0.1.1-windows-' + arch + '.zip');
  }
});

it.each(['1.0.0', '1.2.3-beta.1'])('явный выпуск %s проверяется повторно в Astro', (version) => {
  const dir = mkdtempSync(join(tmpdir(), 'release-downloads-'));
  const file = join(dir, 'release.json');
  try {
    const input = fixture(version);
    vi.stubEnv('SITE_RELEASE_TAG', input.tag_name);
    vi.stubEnv('SITE_RELEASE_FILE', file);
    expect(() => loadReleaseDownloads(['0.1.1'])).toThrow();
    writeFileSync(file, JSON.stringify(input));
    expect(loadReleaseDownloads([version])).toMatchObject({
      version, prerelease: input.prerelease, macos: 'signed', windows: 'unsigned',
    });
    expect(() => loadReleaseDownloads(['0.1.1'])).toThrow();
    input.assets.pop();
    writeFileSync(file, JSON.stringify(input));
    expect(() => loadReleaseDownloads([version])).toThrow();
    vi.stubEnv('SITE_RELEASE_FILE', undefined);
    expect(() => loadReleaseDownloads(['0.1.1'])).toThrow();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

it('отклоняет скрытый выпуск, неверную дату, тег и неоднозначные режимы', () => {
  const input = fixture();
  for (const patch of [
    { draft: true }, { draft: null }, { prerelease: 1 }, { tag_name: 'v0.1.2' },
    { published_at: null }, { published_at: 'нет даты' }, { body: '' },
    { body: input.body + '\nРежим подписи Windows: signed' },
    { body: input.body.replace('unsigned', 'dry-run') },
  ]) {
    expect(() => validateRelease({ ...input, ...patch }, 'v0.1.1')).toThrow();
  }
});

it('отклоняет неверный набор, чужие ссылки и незавершённые вложения', () => {
  const input = fixture();
  const [first, ...tail] = input.assets;
  const extra = { ...first, name: 'unexpected.msix' };
  for (const assets of [
    tail, [...input.assets, extra], [tail[0], ...tail], [extra, ...tail],
    ...[{ size: 0 }, { state: 'new' }, { browser_download_url: 'https://example.org/' },
      { browser_download_url: first.browser_download_url + '?a' }]
      .map(patch => [{ ...first, ...patch }, ...tail]),
  ]) {
    expect(() => validateRelease({ ...input, assets }, 'v0.1.1')).toThrow();
  }
});

it('проверяет тег до запроса', async () => {
  const fetch = vi.fn();
  for (const tag of ['v1.0.0\n', 'v1.0.0/..', 'v1.0.0%2f', '1.2.3', ' v1.0.0', 'v1.0.0-']) {
    await expect(fetchRelease(tag, fetch)).rejects.toThrow();
  }
  expect(fetch).not.toHaveBeenCalled();
});

it('запрашивает точный тег без авторизации, не сохраняет чужой текст', async () => {
  const fetch = vi.fn(async () => Response.json(fixture()));
  const release = await fetchRelease('v0.1.1', fetch);
  expect(fetch).toHaveBeenCalledWith(
    'https://api.github.com/repos/pese-git/codelab-app/releases/tags/v0.1.1',
    expect.objectContaining({ redirect: 'error', signal: expect.any(AbortSignal) }),
  );
  expect(JSON.stringify(release)).not.toContain('Текст новости');
  expect(release.assets).toHaveLength(14);
});

it('блокирует редирект, ошибку API, черновик и превышение размера без Content-Length', async () => {
  for (const response of [
    Response.redirect('https://example.org/'), new Response(null, { status: 403 }),
    Response.json({ ...fixture(), draft: true }),
    Response.json({ ...fixture(), padding: 'a'.repeat(2 * 1024 * 1024) }),
  ]) {
    await expect(fetchRelease('v0.1.1', async () => response)).rejects.toThrow();
  }
});

it('прерывает запрос по таймауту', async () => {
  vi.useFakeTimers();
  const result = fetchRelease('v0.1.1', (_, init) => new Promise<Response>((_, reject) => {
    init!.signal!.addEventListener('abort', () => reject(new Error('timeout')));
  }));
  const check = expect(result).rejects.toThrow();
  await vi.runAllTimersAsync();
  await check;
});
