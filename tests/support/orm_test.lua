local function loadOrm(scriptDir)
    local root = scriptDir .. '..'

    dofile(scriptDir .. 'support/fivem_stubs.lua')
    dofile(root .. '/core/server/ORM/Dialects/Init.lua')
    dofile(root .. '/core/server/ORM/Dialects/MySQL.lua')
    dofile(root .. '/core/server/ORM/Dialects/Postgres.lua')
    dofile(root .. '/core/server/ORM/Database.lua')
    dofile(root .. '/core/server/ORM/Collection.lua')
    dofile(root .. '/core/server/ORM/QueryBuilder.lua')
    dofile(root .. '/core/server/ORM/Schema.lua')
    dofile(root .. '/core/server/ORM/BaseModel.lua')
end

local function newHarness()
    local tests, failures, passed = {}, {}, 0
    local function test(name, fn)
        tests[#tests + 1] = {name = name, fn = fn}
    end

    local function eq(actual, expected, msg)
        if actual ~= expected then
            error(string.format('%s\n     expected: %s\n     actual:   %s',
                msg or 'assertion failed', tostring(expected), tostring(actual)), 2)
        end
    end

    local function eqList(actual, expected, msg)
        msg = msg or 'list'
        eq(#actual, #expected, msg .. ': length')
        for i = 1, #expected do
            eq(actual[i], expected[i], msg .. ': index ' .. i)
        end
    end

    local function truthy(value, msg)
        if not value then error(msg or 'expected a truthy value', 2) end
    end

    local function falsy(value, msg)
        if value then error(msg or 'expected a falsy value', 2) end
    end

    local function throws(fn, msg)
        if pcall(fn) then error(msg or 'expected an error but none was raised', 2) end
    end

    local function run(suiteName)
        print('Running ' .. suiteName .. ' tests\n')
        for _, registered in ipairs(tests) do
            local ok, err = pcall(registered.fn)
            if ok then
                passed = passed + 1
                print('  ok   - ' .. registered.name)
            else
                failures[#failures + 1] = registered.name
                print('  FAIL - ' .. registered.name)
                print('         ' .. tostring(err):gsub('\n', '\n         '))
            end
        end

        print(string.format('\n%d passed, %d failed', passed, #failures))
        os.exit(#failures == 0 and 0 or 1)
    end

    return {
        test = test,
        eq = eq,
        eqList = eqList,
        truthy = truthy,
        falsy = falsy,
        throws = throws,
        run = run,
    }
end

local function withConnector(name, resource, callback)
    local previousConnector = Database.connector
    local previousExport = rawget(exports, name)
    Database.connector = name
    rawset(exports, name, resource)

    local results = table.pack(pcall(callback))

    rawset(exports, name, previousExport)
    Database.connector = previousConnector

    if not results[1] then
        error(results[2], 0)
    end
    return table.unpack(results, 2, results.n)
end

return {
    loadOrm = loadOrm,
    newHarness = newHarness,
    withConnector = withConnector,
}
