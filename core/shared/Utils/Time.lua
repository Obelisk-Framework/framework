--- Pure time helpers. Pass monotonic timestamps and durations in the same units.
--- Example: `Time.remaining(startedAt, 5000, now)` returns remaining milliseconds.
Time = Time or {}

--- Return true when `duration` has elapsed since `startedAt` (same units).
function Time.hasElapsed(startedAt, duration, now)
    return now - startedAt >= duration
end

--- Return non-negative time left before `duration` elapses (same units).
function Time.remaining(startedAt, duration, now)
    return math.max(duration - (now - startedAt), 0)
end

return Time
