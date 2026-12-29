# Shared utility APIs

The Lua files in this directory are loaded for both client and server by the
`core/shared/**/*.lua` manifest entry. They add capitalized namespaces and do
not modify Lua's built-in `math`, `table`, or `string` libraries.

## Math

Coordinate functions accept FiveM `vector3` values or tables with `x`, `y`,
and `z` fields. Distances are three-dimensional.

```lua
local origin = { x = 0, y = 0, z = 0 }
local target = { x = 3, y = 4, z = 0 }
Math.distance(origin, target)             -- 5
Math.distanceSquared(origin, target)      -- skips sqrt
Math.isWithinDistance(origin, target, 5)  -- inclusive
Math.round(-1.25, 1)                      -- -1.3
Math.normalizeHeading(-1)                 -- 359
```

`Math.clamp(value, min, max)` uses inclusive bounds and errors when the lower
bound exceeds the upper bound. `Math.round(value, decimals)` defaults to zero
decimal places and rounds
midpoints away from zero. `Math.lerp(a, b, t)` does not clamp `t`.
`Math.normalizeHeading(degrees)` returns a value in `[0, 360)`.

## Table

`Table.deepCopy(value)` recursively copies keys and values, preserving cycles
and aliases. It does not copy metatables. `Table.merge(left, right)` returns a
shallow copy where right-hand keys win; neither input is changed.
`Table.isEmpty(value)` checks for any keys. `Table.contains(value, expected)`
searches values. `Table.keys(value)` and `Table.values(value)` return arrays
whose iteration order is unspecified.

```lua
local defaults = { enabled = true }
local overrides = Table.merge(defaults, { enabled = false })
local detached = Table.deepCopy(overrides)
```

## String

`String.trim(value)` removes Lua `%s` whitespace at both ends.
`String.split(value, delimiter)` treats the non-empty delimiter literally and
preserves empty fields. `String.startsWith` and `String.endsWith` compare exact
byte prefixes and suffixes.

```lua
String.split('a.b..c.', '.') -- { 'a', 'b', '', 'c', '' }
String.startsWith('framework', 'frame') -- true
```

## Time

Time helpers are pure: pass a monotonic start timestamp, duration, and current
timestamp in the same units. They do not read a clock themselves.

```lua
Time.hasElapsed(startedAt, 5000, now)
Time.remaining(startedAt, 5000, now) -- zero after expiry
```
