import { access, mkdir, readFile, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { findSigningIdentity, root, run } from './common.mjs';

const local = process.argv.includes('--local');
const bundleID = 'enotix.Fototo';
const archive = root + 'dist/Fototo-AppStore.xcarchive';
const profile = process.env.FOTOTO_STORE_PROFILE ??
  homedir() + '/Library/MobileDevice/Provisioning Profiles/Fototo_App_Store.provisionprofile';
const capture = { encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'] };
const version = JSON.parse(await readFile(root + 'package.json', 'utf8')).version;
const build = process.env.FOTOTO_BUILD_NUMBER ?? '1';
if (!/^\d+(\.\d+){0,2}$/.test(build)) throw new Error('Invalid FOTOTO_BUILD_NUMBER.');

let profileName, team, distribution, installer;
if (!local) {
  try {
    await access(profile);
  } catch {
    throw new Error(`Mac App Store Connect profile for ${bundleID} required. Set FOTOTO_STORE_PROFILE or install the profile at ${profile}`);
  }

  const decoded = root + '.build/StoreProfile.plist';
  await mkdir(root + '.build', { recursive: true });
  run('openssl', ['smime', '-verify', '-inform', 'DER', '-noverify', '-in', profile, '-out', decoded]);
  const get = path => run('/usr/libexec/PlistBuddy', ['-c', `Print :${path}`, decoded],
    { ...capture, stdio: ['ignore', 'pipe', 'pipe'] }).trim();
  const optional = path => {
    try { return get(path); } catch (error) {
      if (error.stderr?.includes('Does Not Exist')) return undefined;
      throw error;
    }
  };
  profileName = get('Name');
  team = get('TeamIdentifier:0');
  if (!/^[A-Z0-9]{10}$/.test(team) ||
      get('Entitlements:com.apple.application-identifier') !== `${team}.${bundleID}` ||
      get('Entitlements:com.apple.developer.team-identifier') !== team ||
      optional('Entitlements:com.apple.security.get-task-allow') === 'true' ||
      optional('ProvisionedDevices') !== undefined || optional('ProvisionsAllDevices') === 'true' ||
      !(Date.parse(get('ExpirationDate')) > Date.now())) {
    throw new Error(`Expected a valid distribution profile for ${team}.${bundleID}.`);
  }
  distribution = findSigningIdentity('Apple Distribution', {
    team, override: process.env.FOTOTO_STORE_IDENTITY, overrideName: 'FOTOTO_STORE_IDENTITY',
  });
  installer = findSigningIdentity('3rd Party Mac Developer Installer', {
    team, override: process.env.FOTOTO_INSTALLER_IDENTITY, overrideName: 'FOTOTO_INSTALLER_IDENTITY',
  });
  if (!distribution || !installer) {
    throw new Error('Install the Apple Distribution and Mac Installer Distribution certificates for the profile’s team.');
  }
  // Xcode resolves manually selected profiles from its user provisioning directories.
}

run('node', ['scripts/build-icons.mjs']);
run('xcodegen', ['generate', '--spec', 'project.yml']);
const flags = ['-quiet', '-project', 'FototoStore.xcodeproj', '-scheme', 'Fototo', '-configuration', 'Release',
  '-destination', 'generic/platform=macOS', `MARKETING_VERSION=${version}`, `CURRENT_PROJECT_VERSION=${build}`];

if (local) {
  const derived = root + '.build/StoreLocal';
  run('xcodebuild', [...flags, '-derivedDataPath', derived, 'CODE_SIGN_STYLE=Manual', 'CODE_SIGN_IDENTITY=-', 'CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO',
    'DEVELOPMENT_TEAM=', 'PROVISIONING_PROFILE_SPECIFIER=', 'build']);
  const app = derived + '/Build/Products/Release/Fototo.app';
  run('codesign', ['--verify', '--deep', '--strict', app]);
  run('codesign', ['-d', '--entitlements', '-', app]);
  const architectures = run('xcrun', ['lipo', '-archs', app + '/Contents/MacOS/Fototo'], capture).trim().split(/\s+/);
  if (!architectures.includes('arm64') || !architectures.includes('x86_64')) {
    throw new Error('Expected an Apple Silicon and Intel universal binary.');
  }
  console.log(app);
} else {
  await mkdir(root + 'dist', { recursive: true });
  run('xcodebuild', [...flags, '-archivePath', archive, 'CODE_SIGN_STYLE=Manual',
    `CODE_SIGN_IDENTITY=${distribution}`, `DEVELOPMENT_TEAM=${team}`, `PROVISIONING_PROFILE_SPECIFIER=${profileName}`, 'archive']);
  const exportOptions = root + 'dist/ExportOptions-AppStore.plist';
  const xml = text => text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  await writeFile(exportOptions, `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>teamID</key><string>${team}</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>${xml(distribution)}</string>
<key>installerSigningCertificate</key><string>${xml(installer)}</string>
<key>provisioningProfiles</key><dict><key>${bundleID}</key><string>${xml(profileName)}</string></dict>
</dict></plist>
`);
  const exportPath = root + 'dist/appstore';
  run('xcodebuild', ['-exportArchive', '-archivePath', archive, '-exportPath', exportPath,
    '-exportOptionsPlist', exportOptions]);
  const pkg = exportPath + '/Fototo.pkg';
  run('xattr', ['-cr', pkg]);
  run('pkgutil', ['--check-signature', pkg]);
  console.log(pkg);
}
