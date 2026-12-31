const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const source = fs.readFileSync(path.join(__dirname, '../core/server/ORM/UUIDRuntime.js'), 'utf8');
const registered = {};
const fixedMilliseconds = 1735689600123;
const runtimeDate = { now: () => fixedMilliseconds };

vm.runInNewContext(source, {
    Date: runtimeDate,
    exports: (name, fn) => { registered[name] = fn; },
    require,
});

assert.strictEqual(typeof registered.generateUuidV7, 'function', 'runtime export is registered');
const uuid = registered.generateUuidV7();
assert.match(uuid, /^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/,
    'runtime output is a canonical UUIDv7');
assert.strictEqual(uuid.replaceAll('-', '').slice(0, 12), fixedMilliseconds.toString(16).padStart(12, '0'),
    'UUID timestamp prefix uses the current Unix milliseconds');

for (const timestamp of [-1, 0x1000000000000]) {
    const outOfRange = { generateUuidV7: null };
    vm.runInNewContext(source, {
        Date: { now: () => timestamp },
        exports: (name, fn) => { outOfRange[name] = fn; },
        require,
    });
    assert.throws(outOfRange.generateUuidV7, /UUIDv7 timestamp is outside/, 'out-of-range timestamps fail closed');
}

console.log('UUID runtime checks passed');
