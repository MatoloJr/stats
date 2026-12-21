/* global console, process */
// Every GSettings key must do something, and every key the code touches
// must exist. Run with `node tests/settings.test.mjs` (make test runs it).
//
// 1. Each schema key is read at run time (extension.js or lib/), so no
//    switch in Preferences or the dashboard is a dead control.
// 2. Each key the code reads, writes or binds (get_*/set_*, addSwitch,
//    addSpin, addCombo, changed::, reset, keybindings) is in the schema, so a
//    misspelled key cannot ship.

import {readFileSync, readdirSync, statSync} from 'node:fs';
import {dirname, join} from 'node:path';
import {fileURLToPath} from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');

function files(dir) {
    return readdirSync(dir).flatMap(name => {
        const path = join(dir, name);
        if (statSync(path).isDirectory())
            return files(path);
        return name.endsWith('.js') ? [path] : [];
    });
}

const schemaText = readFileSync(join(root, 'schemas', 'org.gnome.shell.extensions.stats.gschema.xml'), 'utf8');
const schemaKeys = new Set([...schemaText.matchAll(/<key name="([^"]+)"/g)].map(m => m[1]));

const runtime = [join(root, 'extension.js'), ...files(join(root, 'lib'))];
const all = [...runtime, join(root, 'prefs.js')];
const read = path => readFileSync(path, 'utf8');
const runtimeText = runtime.map(read).join('\n');

// Keys built from a prefix (`${id}-warning`) are read through these ids.
const THRESHOLD_IDS = ['cpu', 'memory', 'storage', 'gpu', 'temp'];
const dynamic = new Set(THRESHOLD_IDS.flatMap(id => [`${id}-warning`, `${id}-critical`]));

const errors = [];

for (const key of schemaKeys) {
    const used = runtimeText.includes(`'${key}'`) ||
        (dynamic.has(key) && /\$\{(id|keys\[0\]|keys\[1\])\}|`\$\{id\}-(warning|critical)`|thresholdKey|get\('[a-z]+-(warning|critical)'\)/.test(runtimeText));
    if (!used)
        errors.push(`schema key '${key}' is never read at run time (a dead setting)`);
}

const patterns = [
    /\.(?:get|set)_(?:string|int|boolean|strv|uint|double)\(\s*'([^']+)'/g,
    /\bset\(\s*'([^']+)'/g,
    /\badd(?:Switch|Spin|Combo)\(\s*\w+,\s*\w+,\s*'([^']+)'/g,
    /'changed::([^']+)'/g,
    /\.reset\(\s*'([^']+)'/g,
    /\['(shortcut-[a-z-]+)'/g,
    /'(shortcut-[a-z-]+)'\s*:/g,
];
for (const path of all) {
    const text = read(path);
    for (const pattern of patterns) {
        for (const match of text.matchAll(pattern)) {
            if (!schemaKeys.has(match[1]))
                errors.push(`${path.slice(root.length + 1)} uses '${match[1]}', which is not in the schema`);
        }
    }
}

if (errors.length) {
    console.error(errors.map(e => `FAIL ${e}`).join('\n'));
    process.exit(1);
}
console.log(`ok: all ${schemaKeys.size} settings are used, and every key in the code exists`);
