import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

export const root = fileURLToPath(new URL('../', import.meta.url));
export const app = root + 'build/Release/Fototo.app';
export const run = (command, args, options = {}) =>
  execFileSync(command, args, { cwd: root, stdio: 'inherit', ...options });

export function findSigningIdentity(kind, { team, override, overrideName } = {}) {
  const listing = run('security', ['find-identity', '-v'], {
    encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'],
  });
  const identities = Array.from(listing.matchAll(/^\s*\d+\)\s+([A-F0-9]{40})\s+"([^"]+)"/gm),
    ([, fingerprint, name]) => ({ fingerprint, name }));
  const matches = identities.filter(({ fingerprint, name }) =>
    name.startsWith(kind + ': ') &&
    (!team || name.endsWith(`(${team})`)) &&
    (!override || override.toUpperCase() === fingerprint || override === name));
  if (matches.length > 1) {
    throw new Error(`Multiple ${kind} certificates match. Select one using ${overrideName}.`);
  }
  if (override && matches.length === 0) {
    throw new Error(`No valid ${kind} certificate matches ${overrideName}.`);
  }
  const selected = matches[0];
  if (!selected) return undefined;
  const duplicateName = identities.some(({ name, fingerprint }) =>
    name === selected.name && fingerprint !== selected.fingerprint);
  return duplicateName ? selected.fingerprint : selected.name;
}

export function developerID() {
  return findSigningIdentity('Developer ID Application', {
    override: process.env.FOTOTO_DEVELOPER_IDENTITY,
    overrideName: 'FOTOTO_DEVELOPER_IDENTITY',
  });
}
