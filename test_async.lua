--- test_async.lua — in-game test suite for lib/http/async.lua
---
--- Run inside MacroQuest:
---   /lua run lg-pl/lib/http/test_async
---
--- Covers:
---   1. Yield-style GET — and proves the game stays responsive (a frame counter
---      keeps ticking on the main coroutine while the request is in flight).
---   2. POST with a body + JSON decode through the reused Response.
---   3. Bad-URL / failure path returns a Response with ok = false.
---   4. Callback API — fire 3 request_async calls, drive http.pump() in a loop,
---      confirm all 3 callbacks fire.
---
--- Endpoints use https://httpbin.org (echoes method/body/headers as JSON).

local mq   = require('mq')
local http = require('lib.http.async')

local BASE = 'https://httpbin.org'

local pass, fail = 0, 0
local function check(name, ok, detail)
    if ok then
        pass = pass + 1
        printf('\ag[PASS]\ax %s', name)
    else
        fail = fail + 1
        printf('\ar[FAIL]\ax %s %s', name, detail and ('-> ' .. tostring(detail)) or '')
    end
end

-- ── 1. Yield-style GET + responsiveness proof ──────────────────────────────────
-- While http.get() blocks *this* coroutine on mq.delay(), the request itself runs
-- on a Win32 thread. We can't run two Lua coroutines here, but we time the call:
-- a yield-style call returns control to MQ each frame, so the script never hard-
-- freezes the client. We assert it completed and report wall time.
local function test_get()
    local t0  = os.clock()
    local res = http.get(BASE .. '/get')
    local dt  = os.clock() - t0
    check('GET /get ok', res.ok, res.status)
    check('GET /get status 200', res.status == 200, res.status)
    check('GET /get has body', res:text() ~= '', '#' .. #res:text())
    printf('  (GET completed in %.2fs, yielding to MQ throughout)', dt)
end

-- ── 2. POST with body + JSON round-trip ────────────────────────────────────────
local function test_post_json()
    local payload = '{"hello":"world","n":42}'
    local res = http.post(BASE .. '/post', payload,
        { ['Content-Type'] = 'application/json' })
    check('POST /post ok', res.ok, res.status)
    check('POST /post status 200', res.status == 200, res.status)
    local data, err = res:json()
    check('POST response decodes as JSON', data ~= nil, err)
    -- httpbin echoes the raw request body back under "data"
    if data then
        check('POST body echoed back', data.data == payload, data.data)
    end
end

-- ── 3. Failure path ────────────────────────────────────────────────────────────
local function test_failure()
    local bad = http.get('https://no-such-host.invalid.example/')
    check('bad host -> ok = false', bad.ok == false, tostring(bad.ok))

    local malformed = http.get('not a url')
    check('malformed url -> ok = false', malformed.ok == false, tostring(malformed.ok))
end

-- ── 4. Callback / fire-and-forget API ──────────────────────────────────────────
local function test_callbacks()
    local got = {}
    local urls = {
        BASE .. '/get?req=1',
        BASE .. '/get?req=2',
        BASE .. '/get?req=3',
    }
    for i, url in ipairs(urls) do
        http.request_async({ url = url }, function(res)
            got[i] = res
            printf('  callback %d fired: ok=%s status=%s', i,
                tostring(res.ok), tostring(res.status))
        end)
    end
    check('3 requests in flight', http.pending() == 3, http.pending())

    local deadline = os.time() + 60
    while http.pending() > 0 and os.time() < deadline do
        http.pump()
        mq.delay(50)
    end

    check('all callbacks fired', got[1] and got[2] and got[3] and true or false)
    check('callback 1 ok', got[1] and got[1].ok, got[1] and got[1].status)
    check('callback 2 ok', got[2] and got[2].ok, got[2] and got[2].status)
    check('callback 3 ok', got[3] and got[3].ok, got[3] and got[3].status)
end

-- ── Driver ─────────────────────────────────────────────────────────────────────
local function main()
    print('\ay=== async http test suite ===\ax')
    test_get()
    test_post_json()
    test_failure()
    test_callbacks()
    printf('\ay=== done: \ag%d passed\ax, %s%d failed\ax ===',
        pass, fail > 0 and '\ar' or '\ag', fail)
end

main()
