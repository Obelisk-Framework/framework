--- SchedulerService - runs ActionService-registered actions on a schedule
--- (interval or cron) configured via admin-editable scheduled_jobs rows.
--- See docs/superpowers/specs/2026-08-16-scheduler-service-design.md.
--- isDue/tick/startTickLoop are added in Tasks 3-4; this file starts with
--- just the CRUD surface.
SchedulerService = {}

--- @param actionId string an ActionService-registered action_id
--- @param scheduleType string 'interval' | 'cron'
--- @param config table { intervalSeconds = number } or { cronExpression = string }
--- @return string id UUID
function SchedulerService.create(actionId, scheduleType, config)
    config = config or {}
    local job = ScheduledJob:create({
        action_id = actionId,
        schedule_type = scheduleType,
        interval_seconds = config.intervalSeconds,
        cron_expression = config.cronExpression,
        enabled = 1,
    })
    return job.id
end

--- @param id string UUID
--- @param attrs table fields to update (action_id, schedule_type, interval_seconds, cron_expression, enabled)
function SchedulerService.update(id, attrs)
    local job = ScheduledJob:find(id)
    if not job then return end
    for key, value in pairs(attrs) do
        job:set(key, value)
    end
    job:save()
end

--- @param id string UUID
function SchedulerService.delete(id)
    local job = ScheduledJob:find(id)
    if job then job:delete() end
end

--- @return table[]
function SchedulerService.list()
    return ScheduledJob:all()
end

--- @param row table scheduled_jobs row
--- @param now number unix epoch seconds
--- @return boolean
function SchedulerService.isDue(row, now)
    if row.schedule_type == 'interval' then
        if not row.last_run_at then
            return true
        end
        return (now - row.last_run_at) >= row.interval_seconds
    elseif row.schedule_type == 'cron' then
        if not CronExpression.matches(row.cron_expression, now) then
            return false
        end
        if not row.last_run_at then
            return true
        end
        -- Don't re-fire within the same matching minute: compare against
        -- the start of "now"'s minute.
        local nowMinuteStart = now - (now % 60)
        return row.last_run_at < nowMinuteStart
    end
    return false
end

--- @param now number unix epoch seconds
function SchedulerService.tick(now)
    local rows = ScheduledJob:where('enabled', 1):get()
    for _, row in ipairs(rows) do
        local ok, err = pcall(function()
            if SchedulerService.isDue(row, now) then
                local ran = ActionService.execute(nil, row.action_id, {})
                if ran then
                    row:set('last_run_at', now)
                    row:save()
                end
            end
        end)
        if not ok then
            print('[SchedulerService] tick: error processing scheduled_jobs row ' .. tostring(row.id) .. ' (action_id=' .. tostring(row.action_id) .. '): ' .. tostring(err))
        end
    end
end

local TICK_INTERVAL_MS = 30000

--- Starts the persistent scheduler poll loop. Call exactly once, from
--- bootstrap.lua after the database and core actions are ready -- never
--- call this from a test (see this task's note in the implementation
--- plan for why: the CreateThread test stub runs synchronously, so an
--- infinite loop here would hang any test that dofiles this file).
function SchedulerService.startTickLoop()
    Citizen.CreateThread(function()
        while not Database.isReady() do
            Citizen.Wait(200)
        end
        while true do
            SchedulerService.tick(os.time())
            Citizen.Wait(TICK_INTERVAL_MS)
        end
    end)
end

return SchedulerService
