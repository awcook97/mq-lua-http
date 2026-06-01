--- async.lua — non-blocking HTTP for MQ, layered over a pure-C WinHTTP worker DLL.
--- The DLL runs blocking I/O on a Win32 thread; Lua only polls an atomic flag,
--- so the MQ coroutine can mq.delay() while a request is in flight.
---
---   local http = require('lib.http.async')
---
---   -- Yield-style (call from inside any MQ script coroutine): looks synchronous,
---   -- but yields to MQ each frame so the game never freezes.
---   local res = http.get('https://api.example.com/data')
---   if res.ok then print(res.status, res:text()) end
---
---   -- Callback / fire-and-forget: drive completions from your main loop.
---   http.request_async({ url = 'https://...' }, function(res) ... end)
---   while running do http.pump(); mq.delay(50) end
local ffi = require('ffi')
local mq  = require('mq')
local sync = require('lib.http')        -- reuse Response (:json/:headers/:header/:text)
local Response = sync.Response

ffi.cdef[[
    void* http_async_start(const char* method, const char* host, int port,
        const char* path, int secure, const char* body, int body_len,
        const char* headers, int timeout_ms);
    int         http_async_poll(void* h);
    int         http_async_status(void* h);
    const char* http_async_body(void* h);
    int         http_async_body_len(void* h);
    const char* http_async_headers(void* h);
    void        http_async_free(void* h);
]]

-- Resolve the DLL sitting next to this file (works regardless of MQ cwd).
local function libDir()
    local src = debug.getinfo(1, 'S').source:gsub('^@', '')
    return src:match('^(.*)[/\\][^/\\]+$')
end
local C
do
    local dir = libDir()
    local ok, lib = pcall(ffi.load, dir and (dir .. '\\http_async.dll') or 'http_async')
    if not ok then ok, lib = pcall(ffi.load, 'http_async') end
    if not ok then error('async http: could not load http_async.dll (' .. tostring(lib) .. ')') end
    C = lib
end

local DEFAULT_TIMEOUT = 30000
local FAIL = Response.new(false, nil, nil, nil)

local function parseUrl(url)
    local scheme, host, portStr, path =
        (url or ''):match('^(https?)://([^/:?#]+):?(%d*)(/?[^%s]*)$')
    if not scheme then return nil end
    local secure = (scheme == 'https')
    local port = tonumber(portStr) or (secure and 443 or 80)
    if path == '' then path = '/' end
    return host, port, path, secure
end

local function joinHeaders(headers)
    if not headers then return '' end
    local t = {}
    for k, v in pairs(headers) do t[#t + 1] = k .. ': ' .. tostring(v) end
    return #t > 0 and (table.concat(t, '\r\n') .. '\r\n') or ''
end

-- Start a request; returns an opaque handle (or nil on bad URL / start failure).
local function start(opts)
    local host, port, path, secure = parseUrl(opts.url)
    if not host then return nil end
    local body = opts.body or ''
    local h = C.http_async_start(
        (opts.method or 'GET'):upper(), host, port, path, secure and 1 or 0,
        #body > 0 and body or nil, #body, joinHeaders(opts.headers),
        math.floor(opts.timeout or DEFAULT_TIMEOUT))
    if h == nil then return nil end
    return h
end

local function collect(h)  -- h must be poll-complete; consumes + frees it
    local state = C.http_async_poll(h)
    local res
    if state == 1 then
        local blen = C.http_async_body_len(h)
        local body = ffi.string(C.http_async_body(h), blen)
        local hp   = C.http_async_headers(h)
        res = Response.new(true, C.http_async_status(h), body,
                           hp ~= nil and ffi.string(hp) or '')
    else
        res = FAIL
    end
    C.http_async_free(h)
    return res
end

local M = { Response = Response }

--- Yield-style request. Call from within an MQ coroutine. Looks synchronous,
--- but mq.delay() yields to MQ each frame while waiting. Returns a Response.
---@param opts table  -- { method, url, body, headers, timeout }
---@return Response
function M.request(opts)
    local h = start(opts)
    if h == nil then return FAIL end
    while C.http_async_poll(h) == 0 do
        mq.delay(20)
    end
    return collect(h)
end

function M.get(url, headers)          return M.request({ method = 'GET',    url = url, headers = headers }) end
function M.post(url, body, headers)   return M.request({ method = 'POST',   url = url, body = body, headers = headers }) end
function M.put(url, body, headers)    return M.request({ method = 'PUT',    url = url, body = body, headers = headers }) end
function M.patch(url, body, headers)  return M.request({ method = 'PATCH',  url = url, body = body, headers = headers }) end
function M.delete(url, headers)       return M.request({ method = 'DELETE', url = url, headers = headers }) end
function M.head(url, headers)         return M.request({ method = 'HEAD',   url = url, headers = headers }) end

-- ── Callback / fire-and-forget API (drive with M.pump() from your main loop) ──
local inflight = {}

--- Begin a request and invoke `cb(res)` later, from within M.pump().
--- Returns a handle you may pass to M.cancel(), or nil if it failed to start.
function M.request_async(opts, cb)
    local h = start(opts)
    if h == nil then if cb then cb(FAIL) end return nil end
    inflight[#inflight + 1] = { h = h, cb = cb }
    return h
end

--- Fire callbacks for any completed requests. Call once per frame.
function M.pump()
    local i = 1
    while i <= #inflight do
        local req = inflight[i]
        if C.http_async_poll(req.h) ~= 0 then
            local res = collect(req.h)
            table.remove(inflight, i)
            if req.cb then req.cb(res) end
        else
            i = i + 1
        end
    end
end

--- Number of requests still in flight (callback API).
function M.pending() return #inflight end

return M
