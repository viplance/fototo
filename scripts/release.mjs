import { mkdtemp, rm, symlink } from 'node:fs/promises';
import { app, developerID, root, run } from './common.mjs';

const identity = developerID();
if (!identity) throw new Error('Developer ID signing certificate is required for release.');
const notarize = !process.argv.includes('--skip-notarize');
const notaryProfile = process.env.NOTARY_PROFILE;
if (notarize && !notaryProfile) throw new Error('Set NOTARY_PROFILE to your local notarytool keychain profile.');
run('npm', ['run', 'build:app']);
const staging = await mkdtemp(root + 'build/dmg-');
const dmg = root + 'build/Fototo.dmg';
try {
  run('ditto', [app, staging + '/Fototo.app']);
  await symlink('/Applications', staging + '/Applications');
  run('hdiutil', ['create', '-volname', 'Fototo', '-srcfolder', staging, '-ov', '-format', 'UDZO', dmg]);
  run('codesign', ['--force', '--sign', identity, '--timestamp', dmg]);
  if (notarize) {
    run('xcrun', ['notarytool', 'submit', dmg, '--keychain-profile', notaryProfile, '--wait']);
    run('xcrun', ['stapler', 'staple', dmg]);
  }
  console.log(dmg);
} finally {
  await rm(staging, { recursive: true, force: true });
}
