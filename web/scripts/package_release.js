// Gives the release in build/web a name and its script and drawing engine a
// folder of that name. Browsers kept files of earlier releases under the old
// addresses, and a script and an engine of two releases do not start together.
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..', '..');
const web = path.join(root, 'build', 'web');
const pubspec = fs.readFileSync(path.join(root, 'pubspec.yaml'), 'utf8');
const build = /^version:\s*\S+\+(\d+)/m.exec(pubspec)[1];
const release = `v${build}-${Math.floor(Date.now() / 1000)}`;

function replace(file, from, to) {
  const target = path.join(web, file);
  const text = fs.readFileSync(target, 'utf8');
  if (!text.includes(from)) throw new Error(`${file} has no ${from}`);
  fs.writeFileSync(target, text.replace(from, to));
}

const folder = path.join(web, 'r', release);
fs.mkdirSync(folder, { recursive: true });
for (const part of ['main.dart.js', 'canvaskit']) {
  fs.renameSync(path.join(web, part), path.join(folder, part));
}
replace('flutter_bootstrap.js', "release = ''", `release = 'r/${release}/'`);
replace('sw.js', "RELEASE = 'dev'", `RELEASE = '${release}'`);

// The service worker keeps a release only when every file of its list is there.
const list = /const PRECACHE = \[([^\]]*)\]/.exec(
  fs.readFileSync(path.join(web, 'sw.js'), 'utf8')
)[1];
const missing = [...list.matchAll(/'([^']+)'/g)]
  .map((match) => match[1])
  .filter((file) => !fs.existsSync(path.join(web, file)));
if (missing.length) throw new Error(`sw.js lists missing files: ${missing}`);

console.log(`Packaged release ${release}`);
