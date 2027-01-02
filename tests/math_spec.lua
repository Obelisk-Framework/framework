--- Unit tests for core/shared/Utils/Math.lua.
--- Run from the repository root: lua5.4 tests/math_spec.lua
local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'

dofile(ROOT .. '/core/shared/Utils/Math.lua')

local tests, failures, passed = {}, {}, 0
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function eq(actual, expected, message)
    if actual ~= expected then
        error((message or 'assertion failed') .. '\n  expected: ' .. tostring(expected) .. '\n  actual:   ' .. tostring(actual), 2)
    end
end

test('distanceSquared: measures three-dimensional coordinates', function()
    eq(Math.distanceSquared({ x = 1, y = 2, z = 3 }, { x = 4, y = 6, z = 15 }), 169)
end)

test('distance: returns Euclidean distance', function()
    eq(Math.distance({ x = 0, y = 0, z = 0 }, { x = 3, y = 4, z = 0 }), 5)
end)

test('isWithinDistance: includes the radius and rejects negative radii', function()
    local origin = { x = 0, y = 0, z = 0 }
    eq(Math.isWithinDistance(origin, { x = 3, y = 4, z = 0 }, 5), true)
    eq(Math.isWithinDistance(origin, { x = 3.01, y = 4, z = 0 }, 5), false)
    eq(Math.isWithinDistance(origin, origin, -1), false)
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
