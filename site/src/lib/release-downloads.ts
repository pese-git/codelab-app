/**
 * Договор между подготовкой выпуска и статической страницей (add-release-downloads, D2–D3).
 * Один валидатор проверяет ответ API и заново проверяет файл на входе Astro.
 * Ссылки создаём по матрице, ни один адрес из недоверенного JSON не идёт в HTML.
 */
import { readFileSync } from 'node:fs';
import { isAbsolute } from 'node:path';
import { repoUrl } from '../site.config.ts';
import snapshot from './release-snapshot.json' with { type: 'json' };

type SigningMode = 'signed' | 'unsigned';

/** Вариант загрузки в разделе продукта. На Windows CLI и агент делят один ZIP. */
export type DownloadFile = {
  product: 'desktop' | 'cli' | 'agent';
  os: 'linux' | 'windows' | 'macos';
  arch: 'x64' | 'arm64' | 'universal';
  name: string;
  url: string;
};

/** Данные одного выпуска для страницы, без текста примечаний GitHub. */
export type ReleaseDownloads = {
  version: string;
  tag: string;
  prerelease: boolean;
  macos: SigningMode;
  windows: SigningMode;
  releaseUrl: string;
  checksumsUrl: string;
  files: DownloadFile[];
};

/** Ограничение из release_version.dart. Проверяем до подстановки тега в URL. */
export function checkReleaseTag(tag: string): void {
  if (typeof tag !== 'string' || !/^v\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$/.test(tag)) {
    throw new Error('Недопустимый тег выпуска');
  }
}

function matrix(tag: string): DownloadFile[] {
  const version = tag.slice(1);
  const files: DownloadFile[] = [];
  function add(product: DownloadFile['product'], os: DownloadFile['os'], arch: DownloadFile['arch'], name: string) {
    files.push({ product, os, arch, name, url: downloadUrl(tag, name) });
  }

  add('desktop', 'macos', 'universal', `CodeLab-${version}-macos-universal.dmg`);
  add('desktop', 'linux', 'x64', `codelab-app_${version}_amd64.deb`);
  add('desktop', 'linux', 'x64', `codelab-app-${version}-linux-x64.tar.gz`);
  for (const arch of ['x64', 'arm64'] as const) {
    add('desktop', 'windows', arch, `codelab-app-${version}-windows-${arch}.zip`);
  }
  for (const product of ['cli', 'agent'] as const) {
    const binary = product === 'cli' ? 'codelab' : 'codelab-agent';
    add(product, 'macos', 'arm64', `${binary}-${version}-macos-arm64`);
    for (const arch of ['x64', 'arm64'] as const) {
      add(product, 'linux', arch, `${binary}-${version}-linux-${arch}`);
      add(product, 'windows', arch, `codelab-cli-${version}-windows-${arch}.zip`);
    }
  }
  return files;
}

function downloadUrl(tag: string, name: string): string {
  return `${repoUrl}/releases/download/${tag}/${name}`;
}

function signingMode(body: string, platform: string): SigningMode {
  const prefix = `Режим подписи ${platform}:`;
  const lines = body.split(/\r?\n/).filter(line => line.trimStart().startsWith(prefix));
  if (lines.length === 1) {
    for (const mode of ['signed', 'unsigned'] as const) {
      if (lines[0] === `${prefix} ${mode}`) return mode;
    }
  }
  throw new Error(`Не удалось однозначно определить режим подписи ${platform}`);
}

function record(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

/**
 * Сверяет вход с ожидаемым тегом и всеми вложениями D3, иначе срывает сборку.
 * Скрипт сохраняет только snapshot. Страница использует только downloads.
 */
export function validateRelease(input: unknown, tag: string) {
  checkReleaseTag(tag);
  if (!record(input) || input.tag_name !== tag || input.draft !== false ||
      typeof input.prerelease !== 'boolean' || typeof input.body !== 'string' ||
      typeof input.published_at !== 'string' || !Number.isFinite(Date.parse(input.published_at)) ||
      !Array.isArray(input.assets)) {
    throw new Error(`Не подтверждена публикация ${tag}`);
  }
  const macos = signingMode(input.body, 'macOS');
  const windows = signingMode(input.body, 'Windows');
  const files = matrix(tag);
  const required = new Set([...files.map(file => file.name), 'SHA256SUMS']);
  const assets = input.assets.map((asset: unknown) => {
    if (!record(asset) || typeof asset.name !== 'string' || !required.delete(asset.name) ||
        asset.state !== 'uploaded' || typeof asset.size !== 'number' ||
        !Number.isSafeInteger(asset.size) || asset.size <= 0 ||
        asset.browser_download_url !== downloadUrl(tag, asset.name)) {
      throw new Error(`Недопустимое или повторное вложение ${tag}`);
    }
    const { name, state, size, browser_download_url } = asset;
    return { name, state, size, browser_download_url };
  });
  if (required.size) throw new Error(`Нет файлов ${tag}: ${[...required].join(', ')}`);

  const downloads: ReleaseDownloads = {
    version: tag.slice(1), tag, prerelease: input.prerelease, macos, windows,
    releaseUrl: `${repoUrl}/releases/tag/${tag}`,
    checksumsUrl: downloadUrl(tag, 'SHA256SUMS'), files,
  };
  return {
    downloads,
    snapshot: {
      tag_name: tag, draft: false, prerelease: input.prerelease, published_at: input.published_at,
      body: `Режим подписи Windows: ${windows}\nРежим подписи macOS: ${macos}`,
      assets,
    },
  };
}

/**
 * При сборке Astro передать версии новостей без v. Для публичной сборки
 * отсутствие новости или подготовленного файла фатально. Только локально
 * допускается отсутствие новости из снимка, тогда скрываем прямые ссылки.
 */
export function loadReleaseDownloads(newsVersions: readonly string[]): ReleaseDownloads | null {
  const { SITE_RELEASE_FILE: file, SITE_RELEASE_TAG: tag } = process.env;
  if (tag === undefined && file === undefined) {
    const { downloads } = validateRelease(snapshot, snapshot.tag_name);
    return newsVersions.includes(downloads.version) ? downloads : null;
  }
  if (!tag || !file || !isAbsolute(file)) {
    throw new Error('Укажите SITE_RELEASE_TAG и абсолютный путь SITE_RELEASE_FILE');
  }
  const { downloads } = validateRelease(JSON.parse(readFileSync(file, 'utf8')), tag);
  if (!newsVersions.includes(downloads.version)) throw new Error(`Нет новости для ${tag}`);
  return downloads;
}
