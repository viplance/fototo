import { copyFile, mkdir, readdir, readFile, writeFile } from 'node:fs/promises';
import { app, developerID, root, run } from './common.mjs';

const target = process.arch === 'arm64' ? 'arm64-apple-macos14' : 'x86_64-apple-macos14';
const sources = (await readdir(root + 'Sources')).filter(name => name.endsWith('.swift'));
const swift = ['swiftc', '-target', target, '-module-cache-path', root + '.build/modules', '-O'];
await mkdir(root + '.build', { recursive: true });
const galleryTest = process.argv.indexOf('--test-gallery');
if (galleryTest !== -1) {
  const folder = process.argv[galleryTest + 1];
  if (!folder) throw new Error('Usage: npm run test:gallery -- <photo-folder>');
  const executable = root + '.build/gallery-performance';
  run('xcrun', [...swift, '-D', 'GALLERY_PERFORMANCE_TEST',
    ...sources.filter(name => name !== 'FototoApp.swift').map(name => 'Sources/' + name),
    'Tests/GalleryPerformance.swift', '-o', executable]);
  run(executable, [folder]);
  process.exit(0);
}
if (process.argv.includes('--test')) {
  run('xcrun', [...swift, 'Sources/Imaging.swift', 'Sources/Localization.swift', 'Sources/Editor.swift', 'Sources/AIService.swift', 'Sources/FolderEdits.swift', 'Sources/PhotoSharing.swift', 'Sources/PhotoViewport.swift', 'Sources/ImageGeometry.swift',
    'Tests/Smoke.swift', '-o', root + '.build/smoke']);
  run(root + '.build/smoke', []);
  process.exit(0);
}

const signing = developerID() ?? (process.env.FOTOTO_ALLOW_ADHOC === '1' ? '-' : null);
if (!signing) {
  throw new Error('Developer ID unavailable. Set FOTOTO_ALLOW_ADHOC=1 for an intentional ad-hoc local build.');
}
const contents = app + '/Contents';
await mkdir(contents + '/MacOS', { recursive: true });
await mkdir(contents + '/Resources', { recursive: true });
const version = JSON.parse(await readFile(root + 'package.json', 'utf8')).version;
await writeFile(contents + '/Info.plist', `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Fototo</string>
<key>CFBundleExecutable</key><string>Fototo</string>
<key>CFBundleIdentifier</key><string>enotix.Fototo</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${version}</string>
<key>CFBundleVersion</key><string>${version}</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>ru</string><string>tr</string><string>ar</string><string>ja</string><string>es</string><string>fr</string></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
`);
run('node', ['scripts/build-icons.mjs']);
run('xcrun', ['actool', '--compile', contents + '/Resources', '--platform', 'macosx',
  '--target-device', 'mac', '--minimum-deployment-target', '14.0', '--app-icon', 'AppIcon',
  '--output-partial-info-plist', root + '.build/AppIconInfo.plist', root + '.build/Assets.xcassets']);
for (const resource of ['PrivacyInfo.xcprivacy', 'Fototo-Privacy.txt']) {
  await copyFile(root + 'Resources/' + resource, contents + '/Resources/' + resource);
}
run('xcrun', [...swift, ...sources.map(name => 'Sources/' + name), '-o', contents + '/MacOS/Fototo']);
run('codesign', ['--force', '--sign', signing, '--options', 'runtime', signing === '-' ? '--timestamp=none' : '--timestamp', app]);
run('codesign', ['--verify', '--deep', '--strict', app]);
console.log(app);
if (process.argv.includes('--open')) run('open', [app]);
