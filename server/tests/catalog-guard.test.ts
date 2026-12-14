import { describe, expect, it } from '@jest/globals';
import { homedir } from 'node:os';
import path from 'node:path';
import { catalogAllowed, normalizeCatalogPath, parseAllowedCatalogs } from '../src/catalog-guard.js';

const NFC = 'Caf\u00e9';
const NFD = 'Cafe\u0301';

describe('parseAllowedCatalogs', () => {
  it.each([undefined, '', '  ', ' ; \n ;'])('leaves writes unguarded for %p', (raw) => {
    expect(parseAllowedCatalogs(raw, 'darwin')).toBeNull();
  });

  it.each(['Catalogs/Scratch.lrcat', './Scratch', '*.lrcat', 'C:\\Cats\\Scratch.lrcat'])(
    'refuses the relative macOS entry %p', (entry) => {
      expect(() => parseAllowedCatalogs(`/Cats;${entry}`, 'darwin'))
        .toThrow(`LIGHTROOM_MCP_ALLOWED_CATALOGS entry "${entry}" is not an absolute path`);
    },
  );

  it('refuses a relative Windows entry', () => {
    expect(() => parseAllowedCatalogs('Cats\\Scratch.lrcat', 'win32')).toThrow('is not an absolute path');
  });

  it('expands ~/ to the home folder', () => {
    const guard = parseAllowedCatalogs('~/Scratch')!;
    expect(catalogAllowed(guard, path.join(homedir(), 'Scratch', 'S.lrcat'))).toBe(true);
    expect(catalogAllowed(guard, path.join(homedir(), 'Real', 'S.lrcat'))).toBe(false);
  });
});

describe('normalizeCatalogPath', () => {
  it.each([
    ['darwin', `/Users/Me/${NFD}/A.lrcat/`, `/users/me/${NFC.toLowerCase()}/a.lrcat`],
    ['linux', '/Users/Me//A/../B.lrcat', '/Users/Me/B.lrcat'],
    ['win32', 'C:\\Users\\Me\\Cats\\', 'c:/users/me/cats'],
    ['win32', 'C:\\', 'c:'],
    ['darwin', '/', '/'],
  ] as const)('normalizes on %s: %p', (platform, raw, expected) => {
    expect(normalizeCatalogPath(raw, platform)).toBe(expected);
  });
});

describe('catalogAllowed', () => {
  it.each([
    ['catalog file', 'darwin', '/Cats/Scratch/Scratch.lrcat', '/Cats/Scratch/Scratch.lrcat', true],
    ['other file in the same folder', 'darwin', '/Cats/Scratch/Scratch.lrcat', '/Cats/Scratch/Real.lrcat', false],
    ['folder holding the catalog', 'darwin', '/Cats/Scratch', '/Cats/Scratch/Scratch.lrcat', true],
    ['folder with a trailing separator', 'darwin', '/Cats/Scratch/', '/Cats/Scratch/Scratch.lrcat', true],
    ['folder two levels up', 'darwin', '/Cats', '/Cats/Scratch/2026/Scratch.lrcat', true],
    ['sibling folder sharing a prefix', 'darwin', '/Cats/Scratch', '/Cats/Scratch2/Scratch.lrcat', false],
    ['parent of the allowed folder', 'darwin', '/Cats/Scratch', '/Cats/Real.lrcat', false],
    ['root', 'darwin', '/', '/Cats/Real.lrcat', true],
    ['* within a name', 'darwin', '/Cats/*/Test-*.lrcat', '/Cats/Jobs/Test-1.lrcat', true],
    ['* never crosses a separator', 'darwin', '/Cats/*.lrcat', '/Cats/Jobs/Test-1.lrcat', false],
    ['* glob over a folder', 'darwin', '/Cats/test-*', '/Cats/Test-June/Test.lrcat', true],
    ['? matches one character', 'darwin', '/Cats/Test-?.lrcat', '/Cats/Test-7.lrcat', true],
    ['? never matches two', 'darwin', '/Cats/Test-?.lrcat', '/Cats/Test-17.lrcat', false],
    ['regex characters are literal', 'darwin', '/Cats/a+b (1)/[x].lrcat', '/Cats/a+b (1)/[x].lrcat', true],
    ['regex characters do not act as patterns', 'darwin', '/Cats/a+b', '/Cats/aab/S.lrcat', false],
    ['NFD catalog, NFC entry', 'darwin', `/Cats/${NFC}`, `/Cats/${NFD}/S.lrcat`, true],
    ['NFC catalog, NFD entry', 'darwin', `/Cats/${NFD}/S.lrcat`, `/Cats/${NFC}/S.lrcat`, true],
    ['NFD catalog, NFC glob', 'darwin', `/Cats/${NFC}*`, `/Cats/${NFD} 2/S.lrcat`, true],
    ['case on macOS', 'darwin', '/cats/scratch', '/Cats/Scratch/S.lrcat', true],
    ['case on Linux', 'linux', '/cats/scratch', '/Cats/Scratch/S.lrcat', false],
    ['Windows backslashes', 'win32', 'C:\\Cats\\Scratch', 'C:\\Cats\\Scratch\\S.lrcat', true],
    ['Windows forward slashes in the entry', 'win32', 'C:/Cats/Scratch', 'C:\\Cats\\Scratch\\S.lrcat', true],
    ['Windows case', 'win32', 'c:\\cats\\SCRATCH\\s.LRCAT', 'C:\\Cats\\Scratch\\S.lrcat', true],
    ['Windows drive root', 'win32', 'D:\\', 'D:\\Cats\\S.lrcat', true],
    ['Windows other drive', 'win32', 'D:\\', 'C:\\Cats\\S.lrcat', false],
    ['Windows glob', 'win32', 'C:\\Cats\\*\\*.lrcat', 'C:\\Cats\\Jobs\\S.lrcat', true],
    ['Windows UNC share', 'win32', '\\\\nas\\photos\\Cats', '\\\\NAS\\Photos\\Cats\\S.lrcat', true],
    ['dot segments are resolved', 'darwin', '/Cats/Real/../Scratch', '/Cats/Scratch/S.lrcat', true],
  ] as const)('%s', (_name, platform, entry, catalog, expected) => {
    expect(catalogAllowed(parseAllowedCatalogs(entry, platform)!, catalog)).toBe(expected);
  });

  it.each([
    ['/Cats/Real.lrcat;/Cats/Scratch', true],
    ['/Cats/Real.lrcat\n/Cats/Scratch\n', true],
    ['/Cats/Real.lrcat\r\n/Cats/Other', false],
  ])('accepts a match against any entry in %p', (raw, expected) => {
    expect(catalogAllowed(parseAllowedCatalogs(raw, 'darwin')!, '/Cats/Scratch/S.lrcat')).toBe(expected);
  });
});
