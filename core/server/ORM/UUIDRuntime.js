// Cryptographic UUIDv7 generator for the server Lua runtime.
// Node's built-in crypto is available in FiveM's server JavaScript runtime.
const { randomBytes } = require('crypto');

function generateUuidV7() {
    const timestamp = Date.now();
    if (!Number.isSafeInteger(timestamp) || timestamp < 0 || timestamp > 0xffffffffffff) {
        throw new RangeError('UUIDv7 timestamp is outside the 48-bit Unix-millisecond range');
    }

    const entropy = randomBytes(10);
    const randA = ((entropy[0] << 4) | (entropy[1] >> 4)).toString(16).padStart(3, '0');
    const randB = ((entropy[2] & 0x3f) | 0x80).toString(16) + entropy.slice(3).toString('hex');
    const timeHex = timestamp.toString(16).padStart(12, '0');

    return `${timeHex.slice(0, 8)}-${timeHex.slice(8)}-7${randA}-${randB.slice(0, 4)}-${randB.slice(4)}`;
}

exports('generateUuidV7', generateUuidV7);
