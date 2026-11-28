import { copyFile, mkdir, writeFile } from 'node:fs/promises';
import { root, run } from './common.mjs';

const catalog = root + '.build/Assets.xcassets';
const iconSet = catalog + '/AppIcon.appiconset';
const info = { author: 'xcode', version: 1 };
await mkdir(iconSet, { recursive: true });
await writeFile(catalog + '/Contents.json', JSON.stringify({ info }, null, 2));

const input = root + 'Resources/Fototo-Art.png';
const rendered = new Set();
const images = [];
for (const points of [16, 32, 128, 256, 512]) {
  for (const scale of [1, 2]) {
    const pixels = points * scale;
    const filename = `Fototo-${pixels}.png`;
    if (!rendered.has(pixels)) {
      run('sips', ['-z', String(pixels), String(pixels), input, '--out', iconSet + '/' + filename],
        { stdio: ['ignore', 'ignore', 'inherit'] });
      rendered.add(pixels);
    }
    images.push({ filename, idiom: 'mac', scale: `${scale}x`, size: `${points}x${points}` });
  }
}
await writeFile(iconSet + '/Contents.json', JSON.stringify({ images, info }, null, 2));
await copyFile(iconSet + '/Fototo-1024.png', root + '.build/Fototo-1024.png');
