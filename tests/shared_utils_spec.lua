--- Unit tests for core/shared/Utils/{Math,Table,String,Time}.lua.
--- Run from the repository root: lua5.4 tests/shared_utils_spec.lua
local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

dofile(ROOT .. '/core/shared/Utils/Math.lua')
dofile(ROOT .. '/core/shared/Utils/Table.lua')
dofile(ROOT .. '/core/shared/Utils/String.lua')
dofile(ROOT .. '/core/shared/Utils/Time.lua')

local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function eq(actual, expected, message)
    if actual ~= expected then
        error((message or 'assertion failed') .. '\n  expected: ' .. tostring(expected) .. '\n  actual:   ' .. tostring(actual), 2)
    end
end
local function truthy(value, message)
    if not value then error(message or 'expected a truthy value', 2) end
end

test('Math.clamp: respects bounds and rejects reversed bounds', function()
    eq(Math.clamp(-1, 0, 10), 0)
    eq(Math.clamp(5, 0, 10), 5)
    eq(Math.clamp(11, 0, 10), 10)
    eq(pcall(Math.clamp, 1, 10, 0), false)
end)

test('Math.round: rounds midpoints away from zero at the requested precision', function()
    eq(Math.round(2.5), 3)
    eq(Math.round(-2.5), -3)
    eq(Math.round(1.25, 1), 1.3)
    eq(Math.round(-1.25, 1), -1.3)
    eq(pcall(Math.round, 1, -1), false)
    eq(pcall(Math.round, 1, 1.5), false)
    eq(pcall(Math.round, 1, false), false)
end)

test('Math.lerp: interpolates and allows extrapolation', function()
    eq(Math.lerp(2, 10, 0.25), 4)
    eq(Math.lerp(2, 10, 1.5), 14)
end)

test('Math.normalizeHeading: normalizes negative and wrapped headings', function()
    eq(Math.normalizeHeading(360), 0)
    eq(Math.normalizeHeading(-1), 359)
    eq(Math.normalizeHeading(721), 1)
end)

test('Table.deepCopy: copies nested values, keys, and cyclic aliases', function()
    local shared = { value = 1 }
    local key = { name = 'key' }
    local source = { left = shared, right = shared, [key] = 'value' }
    source.self = source
    setmetatable(source, { marker = true })

    local copy = Table.deepCopy(source)
    truthy(copy ~= source)
    truthy(copy.left ~= shared)
    eq(copy.left, copy.right)
    eq(copy.self, copy)
    eq(getmetatable(copy), nil)
    local copiedKey
    for candidate in pairs(copy) do
        if type(candidate) == 'table' then copiedKey = candidate end
    end
    truthy(copiedKey ~= key)
    eq(copy[copiedKey], 'value')
    copy.left.value = 2
    eq(source.left.value, 1)
end)

test('Table.merge: is shallow, non-mutating, and lets right values win', function()
    local left = { value = 1, nested = { left = true } }
    local right = { value = 2, extra = true }
    local merged = Table.merge(left, right)
    eq(merged.value, 2)
    eq(merged.extra, true)
    eq(merged.nested, left.nested)
    eq(left.value, 1)
    eq(right.value, 2)
end)

test('Table.isEmpty, contains, keys, and values work with map tables', function()
    local values = { first = 'apple', second = 'pear' }
    eq(Table.isEmpty({}), true)
    eq(Table.isEmpty(values), false)
    eq(Table.contains(values, 'pear'), true)
    eq(Table.contains(values, 'missing'), false)
    local keys, items = Table.keys(values), Table.values(values)
    eq(#keys, 2)
    eq(#items, 2)
    truthy(Table.contains(keys, 'first'))
    truthy(Table.contains(items, 'apple'))
end)

test('String.trim: removes whitespace from both ends', function()
    eq(String.trim('\t  hello world \n'), 'hello world')
    eq(String.trim('  '), '')
end)

test('String.split: treats delimiter literally and preserves empty fields', function()
    local parts = String.split('a.b..c.', '.')
    eq(#parts, 5)
    eq(parts[1], 'a')
    eq(parts[2], 'b')
    eq(parts[3], '')
    eq(parts[4], 'c')
    eq(parts[5], '')
    eq(pcall(String.split, 'abc', ''), false)
end)

test('String.startsWith and endsWith: match exact prefixes and suffixes', function()
    eq(String.startsWith('framework', 'frame'), true)
    eq(String.startsWith('framework', 'work'), false)
    eq(String.endsWith('framework', 'work'), true)
    eq(String.endsWith('framework', 'frame'), false)
    eq(String.startsWith('', ''), true)
    eq(String.endsWith('', ''), true)
end)

test('Time helpers: use explicit monotonic timestamps in caller units', function()
    eq(Time.hasElapsed(100, 10, 109), false)
    eq(Time.hasElapsed(100, 10, 110), true)
    eq(Time.remaining(100, 10, 109), 1)
    eq(Time.remaining(100, 10, 110), 0)
    eq(Time.remaining(100, 10, 120), 0)
end)

for _, item in ipairs(tests) do
    local ok, err = pcall(item.fn)
    if ok then
        passed = passed + 1
        print('  PASS  ' .. item.name)
    else
        local message = item.name .. ': ' .. tostring(err)
        failures[#failures + 1] = message
        print('  FAIL  ' .. message)
    end
end

print(string.format('\n%d passed, %d failed', passed, #failures))
if #failures > 0 then os.exit(1) end
