import { build } from 'esbuild';
import { cp, copyFile, mkdir, readFile, writeFile, readdir } from 'node:fs/promises';

const native = 'apps/mobile/modules/timestick-native/ios/FactoryFirmware';
const alias = (name) => './apps/studio/' + name;
// Keep desktop and iOS outputs separate, including for concurrent Xcode builds.
const ios = process.argv.includes('--ios');
const out = ios ? '.build/ios/TimeStick' : 'dist';
await build({
  entryPoints: [ios ? 'apps/studio/index.ios.tsx' : 'apps/studio/index.tsx'],
  bundle: true, minify: true, jsx: 'automatic',
  target: ['safari17', 'chrome104', 'firefox115'], outfile: out + '/stick.js',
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
const html = await readFile('apps/studio/index.html', 'utf8');
// All firmware downloads use the native transport. Only Tauri needs local IPC.
const appleHTML = html.replace(/connect-src [^;]+;/, "connect-src 'none';");
await writeFile(out + '/index.html', ios ? appleHTML : html);
await copyFile('Assets.xcassets/TimeStickMark.imageset/TimeStickMark.svg', out + '/TimeStickMark.svg');
await copyFile('NOTICE.md', out + '/NOTICE.md');
const licenses = [await readFile('apps/mobile/LICENSE','utf8')];
const lock = JSON.parse(await readFile('package-lock.json', 'utf8'));
for (const [path, pkg] of Object.entries(lock.packages)) {
  if (pkg.dev || !path) continue;
  const name = (await readdir(path)).find(file => /^licen[cs]e(\.|$)/i.test(file));
  licenses.push(path.slice(13) + ' ' + pkg.version + '\n' + (name
    ? await readFile(path + '/' + name, 'utf8') : [pkg.license,pkg.resolved].join(' ')));
}
await writeFile(out + '/licenses.txt', licenses.join('\n\n'));
const appleDir = ios ? out : '.build/TimeStick';
if (!ios) {
  await mkdir(appleDir, {recursive:true});
  await cp(out, appleDir, { recursive: true });
  await writeFile(appleDir + '/index.html', appleHTML);
}
await cp(native, appleDir + '/FactoryFirmware', { recursive: true });
