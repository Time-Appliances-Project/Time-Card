import { build } from 'esbuild';
import { cp, copyFile, mkdir, readFile, writeFile, readdir } from 'node:fs/promises';

const native = 'apps/mobile/modules/timestick-native/ios/FactoryFirmware';
const alias = (name) => './apps/studio/' + name;
await build({
  entryPoints: ['apps/studio/index.tsx'], bundle: true, minify: true, jsx: 'automatic',
  target: ['safari17', 'chrome104', 'firefox115'], outfile: 'dist/stick.js',
  define: { 'process.env.NODE_ENV': '"production"', __DEV__: 'false' },
  resolveExtensions: ['.web.ts', '.web.tsx', '.ts', '.tsx', '.js', '.json'],
  alias: {
    '@': './apps/mobile/src', 'react-native': 'react-native-web',
    'react-native-svg': alias('svg.tsx'), 'react-native-reanimated': alias('animate.tsx'),
    'expo-router': alias('router.tsx'), '@react-native-async-storage/async-storage': alias('storage.ts'),
    ...Object.fromEntries(['expo-status-bar','expo-application','expo-constants','react-native-safe-area-context']
      .map(name => [name, alias('basic.tsx')]))
  }
});
await copyFile('apps/studio/index.html', 'dist/index.html');
await copyFile('Assets.xcassets/TimeStickMark.imageset/TimeStickMark.svg', 'dist/TimeStickMark.svg');
await copyFile('NOTICE.md', 'dist/NOTICE.md');
const licenses = [await readFile('apps/mobile/LICENSE','utf8')];
const lock = JSON.parse(await readFile('package-lock.json', 'utf8'));
for (const [path, pkg] of Object.entries(lock.packages)) {
  if (pkg.dev || !path) continue;
  const name = (await readdir(path)).find(file => /^licen[cs]e(\.|$)/i.test(file));
  licenses.push(path.slice(13) + ' ' + pkg.version + '\n' + (name
    ? await readFile(path + '/' + name, 'utf8') : [pkg.license,pkg.resolved].join(' ')));
}
await writeFile('dist/licenses.txt', licenses.join('\n\n'));
await mkdir('.build/TimeStick', {recursive:true});
await cp('dist', '.build/TimeStick', { recursive: true });
await cp(native, '.build/TimeStick/FactoryFirmware', { recursive: true });
