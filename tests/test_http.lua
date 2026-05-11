--- tests/test_http.lua
--- Comprehensive test suite for lib/http.
---
--- Run from MacroQuest:
---   /lua run lib/http/tests/test_http
---
--- The suite is split into two halves:
---   1. Unit tests  – purely in-process, no network required.
---   2. Integration – real HTTPS requests to httpbin.org.
---      Set SKIP_NETWORK = true to run only unit tests.

local SKIP_NETWORK = false

-- ── require ────────────────────────────────────────────────────────────────────

local http = require('lib.http')
-- local json = require('json2lua')

-- ── Minimal test runner ────────────────────────────────────────────────────────

local T = { pass = 0, fail = 0, _suite = '' }

local function suite(name)
    T._suite = name
    print(('\n\ay----- %s -----\ax'):format(name))
end

local function it(desc, fn)
    local ok, err = pcall(fn)
    if ok then
        T.pass = T.pass + 1
        print(('  \ag[PASS]\ax %s'):format(desc))
    else
        T.fail = T.fail + 1
        print(('  \ar[FAIL]\ax %s\n         %s'):format(desc, tostring(err)))
    end
end

-- Assertion helpers -----------------------------------------------------------

local function eq(a, b, label)
    if a ~= b then
        error(('%s\n         got      %s\n         expected %s')
            :format(label or 'values not equal', tostring(a), tostring(b)), 2)
    end
end

local function neq(a, b, label)
    if a == b then
        error(('%s: both are %s'):format(label or 'expected different', tostring(a)), 2)
    end
end

local function isTrue(v, label)
    if not v then
        error(('%s (got %s)'):format(label or 'expected truthy', tostring(v)), 2)
    end
end

local function isFalse(v, label)
    if v then
        error(('%s (got %s)'):format(label or 'expected falsy', tostring(v)), 2)
    end
end

local function isNil(v, label)
    if v ~= nil then
        error(('%s (got %s)'):format(label or 'expected nil', tostring(v)), 2)
    end
end

local function notNil(v, label)
    if v == nil then
        error(label or 'expected non-nil', 2)
    end
end

local function isType(v, t, label)
    if type(v) ~= t then
        error(('%s (got %s, expected %s)'):format(label or 'wrong type', type(v), t), 2)
    end
end

local function contains(str, sub, label)
    if not str:find(sub, 1, true) then
        error(('%s: %q not found in %q'):format(label or 'substring not found', sub, str), 2)
    end
end

-- Print a labeled input/output value. Strings longer than 150 chars are truncated.
local function log(label, val)
    local s
    if val == nil then
        s = 'nil'
    elseif type(val) == 'string' and #val > 150 then
        s = val:sub(1, 150) .. '...'
    else
        s = tostring(val)
    end
    print(('     \ay%s:\ax %s'):format(label, s))
end

-- ── Synthetic raw-header block used by unit tests ─────────────────────────────

local FAKE_HEADERS = table.concat({
    'HTTP/1.1 200 OK',
    'Content-Type: application/json; charset=utf-8',
    'X-Request-Id: abc-123',
    'X-Duplicate: first',
    'X-Duplicate: second',
    'Content-Length: 42',
    '', '',
}, '\r\n')

-- ═══════════════════════════════════════════════════════════════════════════════
-- 1. RESPONSE – unit tests (no network)
-- ═══════════════════════════════════════════════════════════════════════════════

suite('Response.new - construction')

it('ok field is stored correctly (true)', function()
    local r = http.Response.new(true, 200, 'hello', FAKE_HEADERS)
    isTrue(r.ok, 'ok should be true')
end)

it('ok field is stored correctly (false)', function()
    local r = http.Response.new(false, nil, nil, nil)
    isFalse(r.ok, 'ok should be false')
end)

it('status field is stored', function()
    local r = http.Response.new(true, 404, '', FAKE_HEADERS)
    eq(r.status, 404, 'status')
end)

it('body field is stored', function()
    local r = http.Response.new(true, 200, 'the body', FAKE_HEADERS)
    eq(r.body, 'the body', 'body')
end)

it('rawHeaders field is stored', function()
    local r = http.Response.new(true, 200, '', FAKE_HEADERS)
    eq(r.rawHeaders, FAKE_HEADERS, 'rawHeaders')
end)

it('all fields nil on failure sentinel', function()
    local r = http.Response.new(false, nil, nil, nil)
    isNil(r.status, 'status should be nil')
    isNil(r.body,   'body should be nil')
    isNil(r.rawHeaders, 'rawHeaders should be nil')
end)

-- ── Response:text() ──────────────────────────────────────────────────────────

suite('Response:text()')

it('returns body string when body is set', function()
    local r = http.Response.new(true, 200, 'hello world', nil)
    log('input body', 'hello world')
    log('text()',     r:text())
    eq(r:text(), 'hello world', 'text()')
end)

it('returns empty string when body is nil', function()
    local r = http.Response.new(false, nil, nil, nil)
    log('input body', nil)
    log('text()',     r:text())
    eq(r:text(), '', 'text() on nil body')
end)

it('returns empty string when body is empty string', function()
    local r = http.Response.new(true, 204, '', nil)
    log('input body', '(empty string)')
    log('text()',     r:text())
    eq(r:text(), '', 'text() on empty body')
end)

-- ── Response:header() ────────────────────────────────────────────────────────

suite('Response:header()')

it('returns nil when rawHeaders is nil', function()
    local r = http.Response.new(false, nil, nil, nil)
    isNil(r:header('Content-Type'), 'header on nil rawHeaders')
end)

it('finds an existing header (matching case)', function()
    local r = http.Response.new(true, 200, '', FAKE_HEADERS)
    log('query',  'Content-Type')
    log('result', r:header('Content-Type'))
    eq(r:header('Content-Type'), 'application/json; charset=utf-8', 'Content-Type')
end)

it('is case-insensitive (lower-case name)', function()
    local r = http.Response.new(true, 200, '', FAKE_HEADERS)
    log('query',  'content-type')
    log('result', r:header('content-type'))
    eq(r:header('content-type'), 'application/json; charset=utf-8', 'content-type')
end)

it('is case-insensitive (upper-case name)', function()
    local r = http.Response.new(true, 200, '', FAKE_HEADERS)
    log('query',  'CONTENT-TYPE')
    log('result', r:header('CONTENT-TYPE'))
    eq(r:header('CONTENT-TYPE'), 'application/json; charset=utf-8', 'CONTENT-TYPE')
end)

it('finds a custom request-id header', function()
    local r = http.Response.new(true, 200, '', FAKE_HEADERS)
    log('query',  'X-Request-Id')
    log('result', r:header('X-Request-Id'))
    eq(r:header('X-Request-Id'), 'abc-123', 'X-Request-Id')
end)

it('returns nil for a header that does not exist', function()
    local r = http.Response.new(true, 200, '', FAKE_HEADERS)
    log('query',  'X-Nonexistent')
    log('result', r:header('X-Nonexistent'))
    isNil(r:header('X-Nonexistent'), 'missing header')
end)

it('returns Content-Length as string', function()
    local r = http.Response.new(true, 200, '', FAKE_HEADERS)
    log('query',  'content-length')
    log('result', r:header('content-length'))
    eq(r:header('content-length'), '42', 'Content-Length')
end)

-- ── Response:headers() ───────────────────────────────────────────────────────

suite('Response:headers()')

it('returns empty table when rawHeaders is nil', function()
    local r = http.Response.new(false, nil, nil, nil)
    local h = r:headers()
    isType(h, 'table', 'headers() type')
    local count = 0
    for _ in pairs(h) do count = count + 1 end
    eq(count, 0, 'should be empty')
end)

it('content-type key is present and lower-cased', function()
    local r = http.Response.new(true, 200, '', FAKE_HEADERS)
    local h = r:headers()
    log('content-type', h['content-type'])
    notNil(h['content-type'], 'content-type key')
    eq(h['content-type'], 'application/json; charset=utf-8', 'content-type value')
end)

it('content-length key present', function()
    local r = http.Response.new(true, 200, '', FAKE_HEADERS)
    local h = r:headers()
    log('content-length', h['content-length'])
    eq(h['content-length'], '42', 'content-length value')
end)

it('all returned keys are lower-cased strings', function()
    local r = http.Response.new(true, 200, '', FAKE_HEADERS)
    for k in pairs(r:headers()) do
        isType(k, 'string', 'key type')
        eq(k, k:lower(), 'key should be lower-cased: ' .. k)
    end
end)

it('status line is not included as a header key', function()
    local r = http.Response.new(true, 200, '', FAKE_HEADERS)
    local h = r:headers()
    isNil(h['http/1.1 200 ok'], 'status line should not appear as header')
end)

-- ── Response:json() ──────────────────────────────────────────────────────────

suite('Response:json()')

it('returns nil + "empty body" when body is nil', function()
    local r = http.Response.new(true, 200, nil, nil)
    local val, err = r:json()
    isNil(val, 'val should be nil')
    isType(err, 'string', 'err should be string')
    contains(err, 'empty', 'err message')
end)

it('returns nil + error when body is empty string', function()
    local r = http.Response.new(true, 204, '', nil)
    local val, err = r:json()
    isNil(val, 'val should be nil')
    notNil(err, 'err should be non-nil')
end)

it('decodes a valid JSON object when json lib is available', function()
    local body_str = '{"key":"value","n":7}'
    log('input body', body_str)
    local r = http.Response.new(true, 200, body_str, nil)
    local val, err = r:json()
    log('decoded.key', val and tostring(val.key) or tostring(err))
    log('decoded.n',   val and tostring(val.n)   or tostring(err))
    isNil(err, 'err should be nil on valid JSON')
    isType(val, 'table', 'decoded value should be a table')
    eq(val.key, 'value', 'decoded key')
    eq(val.n, 7, 'decoded number')
end)

it('returns nil + error on invalid JSON when lib available', function()
    local body_str = '{not valid json!!}'
    log('input body', body_str)
    local r = http.Response.new(true, 200, body_str, nil)
    local val, err = r:json()
    log('decode error', err)
    isNil(val, 'val should be nil on bad JSON')
    notNil(err, 'err should describe the failure')
end)

-- ── Response:__tostring() ────────────────────────────────────────────────────

suite('Response:__tostring()')

it('includes ok=true for a successful response', function()
    local r = http.Response.new(true, 200, 'hello', FAKE_HEADERS)
    local s = tostring(r)
    log('tostring', s)
    isType(s, 'string', '__tostring return type')
    contains(s, 'ok=true', '__tostring ok field')
end)

it('includes status code', function()
    local r = http.Response.new(true, 404, 'not found', FAKE_HEADERS)
    local s = tostring(r)
    log('tostring', s)
    contains(s, '404', 'status in tostring')
end)

it('includes body byte count', function()
    local body = 'abcde'
    local r = http.Response.new(true, 200, body, nil)
    local s = tostring(r)
    log('tostring', s)
    contains(s, '5 bytes', 'byte count in tostring')
end)

it('shows 0 bytes when body is nil', function()
    local r = http.Response.new(false, nil, nil, nil)
    local s = tostring(r)
    log('tostring', s)
    contains(s, '0 bytes', '0 bytes when body nil')
end)

-- ═══════════════════════════════════════════════════════════════════════════════
-- 2. SESSION – unit tests (no network)
-- ═══════════════════════════════════════════════════════════════════════════════

suite('Session.new')

it('returns a Session-like table', function()
    local s = http.Session.new()
    isType(s, 'table', 'Session.new returns table')
    s:close()
end)

it('accepts agent option', function()
    local s = http.Session.new({ agent = 'TestAgent/1.0' })
    isType(s, 'table', 'Session with agent option')
    s:close()
end)

it('accepts timeout option', function()
    local s = http.Session.new({ timeout = 5000 })
    isType(s, 'table', 'Session with timeout option')
    s:close()
end)

it('_timeout field reflects provided timeout', function()
    local s = http.Session.new({ timeout = 12345 })
    eq(s._timeout, 12345, '_timeout field')
    s:close()
end)

-- ── Session:close() ──────────────────────────────────────────────────────────

suite('Session:close()')

it('sets _hSess to nil after close', function()
    local s = http.Session.new()
    s:close()
    isNil(s._hSess, '_hSess should be nil after close')
end)

it('is idempotent - double-close does not error', function()
    local s = http.Session.new()
    s:close()
    s:close()  -- must not throw
end)

it('returns FAIL response after close', function()
    local s = http.Session.new()
    s:close()
    local res = s:get('https://httpbin.org/get')
    isFalse(res.ok, 'closed session should return ok=false')
end)

-- ── Session:__tostring() ─────────────────────────────────────────────────────

suite('Session:__tostring()')

it('alive=true before close', function()
    local s = http.Session.new()
    contains(tostring(s), 'alive=true', 'alive=true before close')
    s:close()
end)

it('alive=false after close', function()
    local s = http.Session.new()
    s:close()
    contains(tostring(s), 'alive=false', 'alive=false after close')
end)

it('includes connections count', function()
    local s = http.Session.new()
    contains(tostring(s), 'connections=', 'connections field in tostring')
    s:close()
end)

-- ── Error / bad-URL unit tests ────────────────────────────────────────────────

suite('Bad URL handling (no network)')

it('empty URL returns ok=false', function()
    local s = http.Session.new()
    local res = s:request({ url = '' })
    isFalse(res.ok, 'empty URL')
    s:close()
end)

it('missing scheme returns ok=false', function()
    local s = http.Session.new()
    local res = s:request({ url = 'example.com/path' })
    isFalse(res.ok, 'no scheme')
    s:close()
end)

it('ftp:// scheme returns ok=false', function()
    local s = http.Session.new()
    local res = s:request({ url = 'ftp://example.com/file' })
    isFalse(res.ok, 'ftp scheme')
    s:close()
end)

it('module-level request with bad URL returns ok=false', function()
    local res = http.request({ url = 'not-a-url' })
    isFalse(res.ok, 'module request bad url')
end)

-- ═══════════════════════════════════════════════════════════════════════════════
-- 3. INTEGRATION – real network (httpbin.org)
-- ═══════════════════════════════════════════════════════════════════════════════

if SKIP_NETWORK then
    print('\n\ay-- (Network tests skipped - SKIP_NETWORK=true) --\ax')
else

-- Shared session for all integration tests (connection reuse).
local sess = http.Session.new({ agent = 'MQHttpTest/1.0', timeout = 15000 })

-- ── Module-level verb functions ───────────────────────────────────────────────

suite('http.get() - module level')

it('returns ok=true and status 200', function()
    log('> GET', 'https://httpbin.org/get')
    local res = http.get('https://httpbin.org/get')
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

it('body is a non-empty string', function()
    log('> GET', 'https://httpbin.org/get')
    local res = http.get('https://httpbin.org/get')
    log('< status', res.status)
    log('< body',   res.body)
    isType(res.body, 'string', 'body type')
    isTrue(#res.body > 0, 'body non-empty')
end)

it('custom request header is echoed in httpbin response', function()
    log('> GET',          'https://httpbin.org/get')
    log('  header sent',  'X-Test-Header: hello')
    local res = http.get('https://httpbin.org/get', {
        ['X-Test-Header'] = 'hello',
    })
    log('< status', res.status)
    log('< body',   res.body)
    isTrue(res.ok, 'ok')
    contains(res.body, 'X-Test-Header', 'custom header echoed')
end)

it('404 path: ok=true, status=404', function()
    log('> GET', 'https://httpbin.org/status/404')
    local res = http.get('https://httpbin.org/status/404')
    log('< status', res.status)
    isTrue(res.ok, 'ok (connection succeeded)')
    eq(res.status, 404, 'status')
end)

it('500 path: ok=true, status=500', function()
    log('> GET', 'https://httpbin.org/status/500')
    local res = http.get('https://httpbin.org/status/500')
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 500, 'status')
end)

suite('http.post() - module level')

it('returns ok=true and status 200', function()
    log('> POST',   'https://httpbin.org/post')
    log('  body',   'hello')
    local res = http.post('https://httpbin.org/post', 'hello')
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

it('body is echoed in [data] field', function()
    log('> POST',   'https://httpbin.org/post')
    log('  body',   'ping')
    local res = http.post('https://httpbin.org/post', 'ping')
    log('< status', res.status)
    log('< body',   res.body)
    isTrue(res.ok, 'ok')
    contains(res.body, 'ping', 'body echoed')
end)

it('JSON content-type is reflected in response', function()
    log('> POST',          'https://httpbin.org/post')
    log('  body',          '{"x":1}')
    log('  Content-Type',  'application/json')
    local res = http.post('https://httpbin.org/post', '{"x":1}', {
        ['Content-Type'] = 'application/json',
    })
    log('< status', res.status)
    log('< body',   res.body)
    isTrue(res.ok, 'ok')
    contains(res.body, 'application/json', 'content-type echoed')
end)

suite('http.put() - module level')

it('returns ok=true and status 200', function()
    log('> PUT',          'https://httpbin.org/put')
    log('  body',         '{"updated":true}')
    log('  Content-Type', 'application/json')
    local res = http.put('https://httpbin.org/put', '{"updated":true}', {
        ['Content-Type'] = 'application/json',
    })
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

it('body is echoed back', function()
    log('> PUT',   'https://httpbin.org/put')
    log('  body',  'payload')
    local res = http.put('https://httpbin.org/put', 'payload')
    log('< status', res.status)
    log('< body',   res.body)
    contains(res.body, 'payload', 'put body echoed')
end)

suite('http.patch() - module level')

it('returns ok=true and status 200', function()
    log('> PATCH',        'https://httpbin.org/patch')
    log('  body',         '{"delta":1}')
    log('  Content-Type', 'application/json')
    local res = http.patch('https://httpbin.org/patch', '{"delta":1}', {
        ['Content-Type'] = 'application/json',
    })
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

it('body is echoed back', function()
    log('> PATCH',  'https://httpbin.org/patch')
    log('  body',   'delta')
    local res = http.patch('https://httpbin.org/patch', 'delta')
    log('< status', res.status)
    log('< body',   res.body)
    contains(res.body, 'delta', 'patch body echoed')
end)

suite('http.delete() - module level')

it('returns ok=true and status 200', function()
    log('> DELETE', 'https://httpbin.org/delete')
    local res = http.delete('https://httpbin.org/delete')
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

suite('http.head() - module level')

it('returns ok=true and status 200', function()
    log('> HEAD', 'https://httpbin.org/get')
    local res = http.head('https://httpbin.org/get')
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

it('body is empty (HEAD delivers no body)', function()
    log('> HEAD', 'https://httpbin.org/get')
    local res = http.head('https://httpbin.org/get')
    log('< status', res.status)
    log('< body',   res:text())
    isTrue(res.ok, 'ok')
    eq(res:text(), '', 'head body empty')
end)

suite('http.request() - explicit method / module level')

it('GET via request()', function()
    log('> GET', 'https://httpbin.org/get')
    local res = http.request({ method = 'GET', url = 'https://httpbin.org/get' })
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

it('POST via request() with body', function()
    log('> POST',         'https://httpbin.org/post')
    log('  body',         'test-body')
    log('  Content-Type', 'text/plain')
    local res = http.request({
        method  = 'POST',
        url     = 'https://httpbin.org/post',
        body    = 'test-body',
        headers = { ['Content-Type'] = 'text/plain' },
    })
    log('< status', res.status)
    log('< body',   res.body)
    isTrue(res.ok, 'ok')
    contains(res.body, 'test-body', 'body echoed via request()')
end)

it('per-request timeout field accepted', function()
    log('> GET',      'https://httpbin.org/get')
    log('  timeout',  '12000 ms')
    local res = http.request({
        method  = 'GET',
        url     = 'https://httpbin.org/get',
        timeout = 12000,
    })
    log('< status', res.status)
    isTrue(res.ok, 'ok with explicit timeout')
end)

-- ── Session-level verb methods ────────────────────────────────────────────────

suite('Session:get()')

it('returns ok=true and status 200', function()
    log('> GET', 'https://httpbin.org/get')
    local res = sess:get('https://httpbin.org/get')
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

it('connection is cached after first call', function()
    log('> GET (warm-up)', 'https://httpbin.org/get')
    sess:get('https://httpbin.org/get')  -- warm up
    local before = 0
    for _ in pairs(sess._conns) do before = before + 1 end
    sess:get('https://httpbin.org/get')
    local after = 0
    for _ in pairs(sess._conns) do after = after + 1 end
    log('connections before', before)
    log('connections after',  after)
    eq(before, after, 'connection count unchanged after second call')
end)

suite('Session:post()')

it('returns ok=true and status 200', function()
    log('> POST',  'https://httpbin.org/post')
    log('  body',  'body-data')
    local res = sess:post('https://httpbin.org/post', 'body-data')
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

it('body is echoed', function()
    log('> POST',   'https://httpbin.org/post')
    log('  body',   'sessionpost')
    local res = sess:post('https://httpbin.org/post', 'sessionpost')
    log('< status', res.status)
    log('< body',   res.body)
    contains(res.body, 'sessionpost', 'body echoed')
end)

suite('Session:put()')

it('returns ok=true and status 200', function()
    log('> PUT',   'https://httpbin.org/put')
    log('  body',  'put-payload')
    local res = sess:put('https://httpbin.org/put', 'put-payload')
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

suite('Session:patch()')

it('returns ok=true and status 200', function()
    log('> PATCH',  'https://httpbin.org/patch')
    log('  body',   'patch-payload')
    local res = sess:patch('https://httpbin.org/patch', 'patch-payload')
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

suite('Session:delete()')

it('returns ok=true and status 200', function()
    log('> DELETE', 'https://httpbin.org/delete')
    local res = sess:delete('https://httpbin.org/delete')
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

suite('Session:head()')

it('returns ok=true and status 200', function()
    log('> HEAD', 'https://httpbin.org/get')
    local res = sess:head('https://httpbin.org/get')
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

it('body is empty', function()
    log('> HEAD', 'https://httpbin.org/get')
    local res = sess:head('https://httpbin.org/get')
    log('< status', res.status)
    log('< body',   res:text())
    eq(res:text(), '', 'head body empty via session')
end)

suite('Session:request() - explicit opts')

it('explicit DELETE via request()', function()
    log('> DELETE', 'https://httpbin.org/delete')
    local res = sess:request({ method = 'DELETE', url = 'https://httpbin.org/delete' })
    log('< status', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'status')
end)

it('per-request timeout override', function()
    log('> GET',     'https://httpbin.org/get')
    log('  timeout', '8000 ms')
    local res = sess:request({
        method  = 'GET',
        url     = 'https://httpbin.org/get',
        timeout = 8000,
    })
    log('< status', res.status)
    isTrue(res.ok, 'ok with per-request timeout')
end)

-- ── Response header methods on real responses ─────────────────────────────────

suite('Response:header() on live response')

it('content-type present (case-insensitive)', function()
    log('> GET', 'https://httpbin.org/get')
    local res = sess:get('https://httpbin.org/get')
    log('< status',       res.status)
    local ct = res:header('content-type')
    log('< content-type', ct)
    isTrue(res.ok, 'ok')
    notNil(ct, 'content-type present')
    isType(ct, 'string', 'content-type is string')
end)

it('CONTENT-TYPE upper-case lookup works', function()
    log('> GET', 'https://httpbin.org/get')
    local res = sess:get('https://httpbin.org/get')
    local ct = res:header('CONTENT-TYPE')
    log('< CONTENT-TYPE', ct)
    notNil(ct, 'CONTENT-TYPE lookup')
end)

it('missing header returns nil', function()
    log('> GET', 'https://httpbin.org/get')
    local res = sess:get('https://httpbin.org/get')
    local missing = res:header('X-Does-Not-Exist')
    log('< X-Does-Not-Exist', missing)
    isNil(missing, 'missing header nil')
end)

suite('Response:headers() on live response')

it('returns a table', function()
    log('> GET', 'https://httpbin.org/get')
    local res = sess:get('https://httpbin.org/get')
    local hdrs = res:headers()
    local count = 0
    for _ in pairs(hdrs) do count = count + 1 end
    log('< header count', count)
    isType(hdrs, 'table', 'headers() returns table')
end)

it('content-type key present and lower-cased', function()
    log('> GET', 'https://httpbin.org/get')
    local res = sess:get('https://httpbin.org/get')
    local ct = res:headers()['content-type']
    log('< content-type', ct)
    notNil(ct, 'content-type key')
end)

it('all keys are lower-cased', function()
    log('> GET', 'https://httpbin.org/get')
    local res = sess:get('https://httpbin.org/get')
    local hdrs = res:headers()
    local keys = {}
    for k in pairs(hdrs) do keys[#keys + 1] = k end
    table.sort(keys)
    log('< header keys', table.concat(keys, ', '))
    for k in pairs(hdrs) do
        eq(k, k:lower(), 'key lower-cased: ' .. k)
    end
end)

suite('Response:json() on live JSON response')

it('decodes the httpbin /json endpoint', function()
    log('> GET', 'https://httpbin.org/json')
    local res = sess:get('https://httpbin.org/json')
    log('< status', res.status)
    local val, err = res:json()
    log('decode error', err)
    log('result type',  type(val))
    isTrue(res.ok, 'ok')
    isNil(err, 'no decode error: ' .. tostring(err))
    isType(val, 'table', 'decoded value is a table')
end)

it('text/html body returns non-nil error from json()', function()
    log('> GET', 'https://httpbin.org/html')
    local res = sess:get('https://httpbin.org/html')
    log('< status',       res.status)
    log('< content-type', res:header('content-type'))
    local val, err = res:json()
    log('decode error', err)
    isTrue(res.ok, 'ok')
    isNil(val, 'val should be nil for HTML body')
    notNil(err, 'err should describe failure')
end)

-- ── HTTP redirect handling ─────────────────────────────────────────────────────

suite('Redirects (WinHTTP follows automatically)')

it('/redirect/1 resolves to final 200', function()
    log('> GET', 'https://httpbin.org/redirect/1')
    local res = sess:get('https://httpbin.org/redirect/1')
    log('< status (after redirect)', res.status)
    isTrue(res.ok, 'ok')
    eq(res.status, 200, 'final status after redirect')
end)

-- ── Timeout / unreachable host ────────────────────────────────────────────────

suite('Timeout behaviour')

it('short-timeout session fails on a non-routable address', function()
    -- 192.0.2.0/24 is TEST-NET-1 (RFC 5737) - guaranteed non-routable
    log('> GET (1s timeout)', 'http://192.0.2.1/timeout-test')
    local s = http.Session.new({ timeout = 1000 })
    local res = s:get('http://192.0.2.1/timeout-test')
    log('< ok', res.ok)
    isFalse(res.ok, 'should fail on non-routable address')
    s:close()
end)

-- ── Cleanup ───────────────────────────────────────────────────────────────────

sess:close()

end  -- SKIP_NETWORK

-- ═══════════════════════════════════════════════════════════════════════════════
-- Summary
-- ═══════════════════════════════════════════════════════════════════════════════

print(('\n\ay%s\ax'):format(string.rep('-', 50)))
local total = T.pass + T.fail
if T.fail == 0 then
    print(('\agAll %d tests passed.\ax'):format(total))
else
    print(('\ar%d / %d tests FAILED.\ax  \agPassed:\ax %d')
        :format(T.fail, total, T.pass))
end
print(string.rep('-', 50))
