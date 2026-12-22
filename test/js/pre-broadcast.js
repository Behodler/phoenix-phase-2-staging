// Story 158 - pre-broadcast copies of the hand-maintained files the patchers write to. Not a test file.
//
// The patcher tests rehearse a cutover from the state BEFORE its broadcast. The human's broadcasts fill the real book
// and grow the real PauserV2 registry, so a plain copy of the real file stops being that state. These helpers rebuild
// it whatever the real file holds today, and refuse a key or a list the file does not have. (test/helpers/ForkBook.sol
// does the same for the fork tests.)

const assert = require('node:assert/strict');

const ZERO = '0x0000000000000000000000000000000000000000';

/** `src` (a book) with each of `keys` forced to `addr`, whatever address it held. */
function forceBookKeys(src, keys, addr = ZERO) {
    for (const key of keys) {
        const re = new RegExp(`(\\n {2}${key}: ")0x[0-9a-fA-F]{40}"`);
        assert.match(src, re, `book key ${key} present`);
        src = src.replace(re, `$1${addr}"`);
    }
    return src;
}

/** `src` (a book) without the dated `// Updated ...: <marker>` header line the cutover's patcher adds. */
function dropPatcherHeader(src, marker) {
    const isHeader = (l) => l.startsWith('// Updated ') && l.includes(marker);
    return src.split('\n').filter((l) => !isHeader(l)).join('\n');
}

/** `src` (PauserV2Registry.sol) with the append-only list `name` cut back to its first `n` entries. */
function truncateRegistryList(src, name, n) {
    const re = new RegExp(`(function ${name}\\(\\)[^{]*\\{\\n)([\\s\\S]*?)(\\n\\s*\\})`);
    const m = src.match(re);
    assert.ok(m, `registry list ${name} present`);
    const lines = m[2].split('\n');
    const entries = lines.filter((l) => /^\s*a\[\d+\] = 0x[0-9a-fA-F]{40};/.test(l));
    assert.ok(entries.length >= n, `registry list ${name} has at least ${n} entries`);
    const size = lines.find((l) => /a = new address\[\]\(\d+\);/.test(l)).replace(/\(\d+\);/, `(${n});`);
    return src.replace(re, (_, head, body, tail) => head + [size, ...entries.slice(0, n)].join('\n') + tail);
}

module.exports = { ZERO, dropPatcherHeader, forceBookKeys, truncateRegistryList };
