--- http.lua  –  LuaJIT FFI HTTP/HTTPS client for MacroQuest
--- ============================================================
--- WinHTTP-based implementation.  Works inside MQ coroutines –
--- no luasocket / dual-static-LuaJIT conflict.
---
--- Quick-start:
---   local http = require('http')
---
---   local res = http.get('https://api.example.com/data')
---   if res.ok then print(res.status, res.body) end
---
---   local res = http.post('https://api.example.com/items', '{"x":1}', {
---       ['Content-Type'] = 'application/json',
---   })
---
---   local res = http.request({
---       method  = 'PUT',
---       url     = 'https://example.com/resource/1',
---       body    = '{"name":"foo"}',
---       headers = { ['Content-Type'] = 'application/json' },
---       timeout = 10000,  -- ms; overrides session default
---   })
---
---   -- Persistent session (reuses one connection handle per host:port)
---   local sess = http.Session.new({ agent = 'MyBot/1.0', timeout = 5000 })
---   local res  = sess:get('https://example.com/api')
---   sess:close()  -- GC also calls this automatically
---
--- Response API:
---   res.ok               boolean          true when the request completed
---   res.status           number|nil       HTTP status code
---   res.body             string|nil       response body
---   res:header(name)  →  string|nil       case-insensitive single-header lookup
---   res:headers()     →  table<string,string>  all headers, keys lower-cased
---   res:json()        →  value, err       JSON-decoded body (requires a json lib)
---   res:text()        →  string           body, or "" when body is nil

local ffi = require('ffi')

-- ── FFI declarations (guarded against double-cdef across requires) ─────────────

if not _G.__http_cdef_done then
    ffi.cdef[[
        typedef void                *HINTERNET;
        typedef unsigned short       INTERNET_PORT;
        typedef unsigned long        DWORD;
        typedef unsigned long long   DWORD_PTR;
        typedef int                  BOOL;
        typedef const unsigned short *LPCWSTR;
        typedef void                *LPVOID;

        HINTERNET WinHttpOpen(LPCWSTR pszAgentW, DWORD dwAccessType,
            LPCWSTR pszProxyW, LPCWSTR pszProxyBypassW, DWORD dwFlags);
        HINTERNET WinHttpConnect(HINTERNET hSession, LPCWSTR pswzServerName,
            INTERNET_PORT nServerPort, DWORD dwReserved);
        HINTERNET WinHttpOpenRequest(HINTERNET hConnect, LPCWSTR pwszVerb,
            LPCWSTR pwszObjectName, LPCWSTR pwszVersion, LPCWSTR pwszReferrer,
            LPCWSTR *ppwszAcceptTypes, DWORD dwFlags);
        BOOL WinHttpSetTimeouts(HINTERNET hInternet,
            int nResolveTimeout, int nConnectTimeout,
            int nSendTimeout,    int nReceiveTimeout);
        BOOL WinHttpAddRequestHeaders(HINTERNET hRequest, LPCWSTR lpszHeaders,
            DWORD dwHeadersLength, DWORD dwModifiers);
        BOOL WinHttpSendRequest(HINTERNET hRequest, LPCWSTR lpszHeaders,
            DWORD dwHeadersLength, LPVOID lpOptional, DWORD dwOptionalLength,
            DWORD dwTotalLength, DWORD_PTR dwContext);
        BOOL WinHttpReceiveResponse(HINTERNET hRequest, LPVOID lpReserved);
        BOOL WinHttpQueryHeaders(HINTERNET hRequest, DWORD dwInfoLevel,
            LPCWSTR pwszName, LPVOID lpBuffer, DWORD *lpdwBufferLength,
            DWORD *lpdwIndex);
        BOOL WinHttpReadData(HINTERNET hRequest, LPVOID lpBuffer,
            DWORD dwNumberOfBytesToRead, DWORD *lpdwNumberOfBytesRead);
        BOOL WinHttpCloseHandle(HINTERNET hInternet);
    ]]
    _G.__http_cdef_done = true
end

local winhttp = ffi.load('winhttp')

-- ── WinHTTP constants ──────────────────────────────────────────────────────────

local WINHTTP_ACCESS_TYPE_DEFAULT_PROXY = 0
local WINHTTP_FLAG_SECURE               = 0x00800000
local WINHTTP_QUERY_STATUS_CODE         = 19
local WINHTTP_QUERY_FLAG_NUMBER         = 0x20000000
local WINHTTP_QUERY_RAW_HEADERS_CRLF    = 22
local WINHTTP_ADDREQ_FLAG_ADD           = 0x20000000
local WINHTTP_HEADERSIZE_AUTO           = ffi.cast('DWORD', 0xFFFFFFFF)
local INTERNET_DEFAULT_HTTP_PORT        = 80
local INTERNET_DEFAULT_HTTPS_PORT       = 443
local NO_INDEX                          = ffi.cast('DWORD *', nil)

--- Default session timeout in milliseconds (30 s).
local DEFAULT_TIMEOUT = 30000

-- ── Internal helpers ───────────────────────────────────────────────────────────

--- Encode an ASCII/Latin-1 string as a null-terminated UTF-16LE cdata buffer.
---@param s string
---@return ffi.cdata*
local function wide(s)
    local n   = #s
    local buf = ffi.new('unsigned short[?]', n + 1)
    for i = 1, n do buf[i - 1] = s:byte(i) end
    buf[n] = 0
    return buf
end

--- Decode a null-terminated UTF-16LE cdata buffer to a Lua string.
--- Non-ASCII codepoints are replaced with `'?'`.
---@param buf ffi.cdata*
---@return string
local function fromWide(buf)
    local t, i = {}, 0
    while buf[i] ~= 0 do
        t[#t + 1] = string.char(buf[i] < 128 and buf[i] or 63)
        i = i + 1
    end
    return table.concat(t)
end

--- Read the entire response body from an open request handle.
---@param hReq ffi.cdata*
---@return string
local function readBody(hReq)
    local chunks = {}
    local buf    = ffi.new('uint8_t[8192]')
    local nRead  = ffi.new('DWORD[1]')
    while true do
        nRead[0] = 0
        if winhttp.WinHttpReadData(hReq, buf, 8192, nRead) == 0
                or nRead[0] == 0 then break end
        chunks[#chunks + 1] = ffi.string(buf, nRead[0])
    end
    return table.concat(chunks)
end

--- Query the numeric HTTP status code from an open request handle.
---@param hReq ffi.cdata*
---@return number|nil
local function queryStatusCode(hReq)
    local code = ffi.new('DWORD[1]')
    local sz   = ffi.new('DWORD[1]', ffi.sizeof('DWORD'))
    if winhttp.WinHttpQueryHeaders(hReq,
            WINHTTP_QUERY_STATUS_CODE + WINHTTP_QUERY_FLAG_NUMBER,
            nil, code, sz, NO_INDEX) == 0 then
        return nil
    end
    return tonumber(code[0])
end

--- Read the full CRLF-separated response header block as a Lua string.
---@param hReq ffi.cdata*
---@return string
local function queryRawHeaders(hReq)
    local sz = ffi.new('DWORD[1]', 0)
    winhttp.WinHttpQueryHeaders(hReq, WINHTTP_QUERY_RAW_HEADERS_CRLF,
        nil, nil, sz, NO_INDEX)
    if sz[0] == 0 then return '' end
    local buf = ffi.new('unsigned short[?]', sz[0] / 2 + 1)
    if winhttp.WinHttpQueryHeaders(hReq, WINHTTP_QUERY_RAW_HEADERS_CRLF,
            nil, buf, sz, NO_INDEX) == 0 then
        return ''
    end
    return fromWide(buf)
end

-- ── Response ───────────────────────────────────────────────────────────────────

---@class Response
---@field ok         boolean    `true` when the HTTP exchange completed
---@field status     number|nil HTTP status code; `nil` on network failure
---@field body       string|nil Response body; `nil` on network failure
---@field rawHeaders string|nil Raw CRLF header block; `nil` on network failure
local Response   = {}
Response.__index = Response

--- Construct a Response object.  Prefer `Session:request()` over calling this directly.
---@param ok         boolean
---@param status     number|nil
---@param body       string|nil
---@param rawHeaders string|nil
---@return Response
function Response.new(ok, status, body, rawHeaders)
    return setmetatable({
        ok         = ok,
        status     = status,
        body       = body,
        rawHeaders = rawHeaders,
    }, Response)
end

--- Sentinel returned on any network-level failure (avoids nil checks at call sites).
---@type Response
local FAIL = Response.new(false, nil, nil, nil)

--- Look up a single response header value (case-insensitive).
---@param name string Header name, e.g. `"Content-Type"`
---@return string|nil value Header value, or `nil` if not present
function Response:header(name)
    if not self.rawHeaders then return nil end
    local needle   = name:lower() .. ': '
    local haystack = self.rawHeaders:lower()
    local s = haystack:find(needle, 1, true)
    if not s then return nil end
    local valStart = s + #needle
    local valEnd   = self.rawHeaders:find('\r', valStart, true)
    return self.rawHeaders:sub(valStart, valEnd and valEnd - 1 or -1)
end

--- Return all response headers as a flat table.
--- Keys are lower-cased header names; when a header repeats, the last value wins.
---@return table<string,string>
function Response:headers()
    local result = {}
    if not self.rawHeaders then return result end
    -- Each non-blank line that contains ": " is a header field.
    -- The HTTP status line ("HTTP/1.1 200 OK") has no ": " pattern that matches.
    for line in self.rawHeaders:gmatch('[^\r\n]+') do
        local name, value = line:match('^([^:]+):%s*(.-)%s*$')
        if name then
            result[name:lower()] = value
        end
    end
    return result
end

--- Decode the response body as JSON.
---
--- Tries to `require 'json'` then `require 'dkjson'` in order.
--- Returns `nil, errMsg` when no JSON library is available or parsing fails.
---@return any           value   Decoded Lua value, or `nil` on error
---@return string|nil   err     Error message when decoding fails
function Response:json()
    if not self.body or self.body == '' then
        return nil, 'empty body'
    end
    local ok, lib = pcall(require, 'cjson')
    if not ok then 
        print('No cjson')
        ok, lib = pcall(require, 'lib.lawlgames.lg-json') 
    end
    if not ok then 
        print('No lg-json')
        ok, lib = pcall(require, 'dkjson') 
    end
    if not ok then
        return nil, 'no JSON library found (tried "lg-json", "cjson", and "dkjson")'
    end
    -- Wrap in pcall to handle both throwing libs (cjson) and returning-err libs (dkjson).
    local pok, value, _, err = pcall(lib.decode, self.body)
    if not pok then
        return nil, tostring(value)  -- value holds the error message from pcall
    end
    if err then
        return nil, tostring(err)
    end
    return value
end

--- Return the response body as a string (empty string when body is nil).
---@return string
function Response:text()
    return self.body or ''
end

function Response:__tostring()
    return ('Response{ ok=%s, status=%s, body=%d bytes }'):format(
        tostring(self.ok),
        tostring(self.status),
        self.body and #self.body or 0
    )
end

-- ── Session ────────────────────────────────────────────────────────────────────

---@class HttpSessionOptions
---@field agent?   string  User-Agent header value (default `"LuaLibHTTP/1.0"`)
---@field timeout? number  Default request timeout in milliseconds (default `30000`)

---@class Session
---@field _hSess   ffi.cdata*               WinHTTP session handle
---@field _conns   table<string,ffi.cdata*> Connection handles keyed by `"host:port"`
---@field _timeout number                   Default timeout in milliseconds
local Session   = {}
Session.__index = Session

--- Create a new persistent WinHTTP session.
---
--- Connections are opened lazily and cached per unique `host:port` pair for the
--- lifetime of the session, matching the behaviour of keep-alive in luasocket.
---@param opts? HttpSessionOptions
---@return Session
function Session.new(opts)
    opts = opts or {}
    local agent   = opts.agent   or 'LuaLibHTTP/1.0'
    local timeout = opts.timeout or DEFAULT_TIMEOUT
    local hSess   = winhttp.WinHttpOpen(wide(agent),
        WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, nil, nil, 0)
    if hSess ~= nil then
        local t = math.floor(timeout)
        winhttp.WinHttpSetTimeouts(hSess, t, t, t, t)
    end
    return setmetatable({
        _hSess   = hSess,
        _conns   = {},
        _timeout = timeout,
    }, Session)
end

--- Close the session and release all cached connection handles.  Safe to call
--- more than once; subsequent calls are no-ops.
function Session:close()
    for _, hConn in pairs(self._conns) do
        if hConn ~= nil then winhttp.WinHttpCloseHandle(hConn) end
    end
    self._conns = {}
    if self._hSess ~= nil then
        winhttp.WinHttpCloseHandle(self._hSess)
        self._hSess = nil
    end
end

--- `__gc` ensures the session is closed when collected, even without an explicit
--- `Session:close()` call.
Session.__gc = Session.close

function Session:__tostring()
    local n = 0
    for _ in pairs(self._conns) do n = n + 1 end
    return ('Session{ alive=%s, connections=%d }'):format(
        tostring(self._hSess ~= nil), n)
end

--- Internal: return (or lazily create) the cached WinHTTP connection for `host:port`.
---@param host string
---@param port number
---@return ffi.cdata*|nil
function Session:_conn(host, port)
    local key = host .. ':' .. port
    if not self._conns[key] then
        local hConn = winhttp.WinHttpConnect(self._hSess, wide(host), port, 0)
        if hConn == nil then return nil end
        self._conns[key] = hConn
    end
    return self._conns[key]
end

-- ── HttpRequestOptions ─────────────────────────────────────────────────────────

---@class HttpRequestOptions
---@field method?  string                      HTTP verb (default `"GET"`)
---@field url      string                      Fully-qualified URL
---@field body?    string                      Request body
---@field headers? table<string,string|number> Additional request headers
---@field timeout? number                      Per-request timeout override in ms

-- ── Session:request and verb helpers ──────────────────────────────────────────

--- Send an HTTP request and return a `Response`.
---
--- On any network-level failure the returned Response has `ok = false` and all
--- other fields set to `nil`.
---@param opts HttpRequestOptions
---@return Response
function Session:request(opts)
    if self._hSess == nil then return FAIL end

    local method  = (opts.method  or 'GET'):upper()
    local url     = opts.url      or ''
    local body    = opts.body     or ''
    local headers = opts.headers  or {}

    -- Parse URL: scheme://host[:port]/path[?query][#fragment]
    local scheme, host, portStr, path =
        url:match('^(https?)://([^/:?#]+):?(%d*)(/?[^%s]*)$')
    if not scheme then return FAIL end

    local isHttps = (scheme == 'https')
    local port    = tonumber(portStr)
                    or (isHttps and INTERNET_DEFAULT_HTTPS_PORT
                                 or INTERNET_DEFAULT_HTTP_PORT)
    if path == '' then path = '/' end

    local hConn = self:_conn(host, port)
    if hConn == nil then return FAIL end

    local hReq = winhttp.WinHttpOpenRequest(
        hConn, wide(method), wide(path), nil, nil, nil,
        isHttps and WINHTTP_FLAG_SECURE or 0)
    if hReq == nil then return FAIL end

    -- Apply a per-request timeout override when provided.
    if opts.timeout then
        local t = math.floor(opts.timeout)
        winhttp.WinHttpSetTimeouts(hReq, t, t, t, t)
    end

    for k, v in pairs(headers) do
        winhttp.WinHttpAddRequestHeaders(hReq,
            wide(k .. ': ' .. tostring(v) .. '\r\n'),
            WINHTTP_HEADERSIZE_AUTO, WINHTTP_ADDREQ_FLAG_ADD)
    end

    -- Only allocate a body buffer when there is actual content to send.
    local bodyPtr = nil
    local bodyLen = ffi.cast('DWORD', 0)
    if #body > 0 then
        local buf = ffi.new('uint8_t[?]', #body)
        ffi.copy(buf, body, #body)
        bodyPtr = buf
        bodyLen = ffi.cast('DWORD', #body)
    end

    local sent = winhttp.WinHttpSendRequest(hReq, nil, 0,
        bodyPtr, bodyLen, bodyLen, 0)
    if sent ~= 0 then
        winhttp.WinHttpReceiveResponse(hReq, nil)
    end

    -- Collect all response data before closing the request handle.
    local status     = sent ~= 0 and queryStatusCode(hReq)  or nil
    local respBody   = sent ~= 0 and readBody(hReq)          or nil
    local rawHeaders = sent ~= 0 and queryRawHeaders(hReq)   or nil

    winhttp.WinHttpCloseHandle(hReq)
    return Response.new(sent ~= 0, status, respBody, rawHeaders)
end

--- Perform a GET request.
---@param url      string
---@param headers? table<string,string|number>
---@return Response
function Session:get(url, headers)
    return self:request({ method = 'GET', url = url, headers = headers })
end

--- Perform a POST request.
---@param url      string
---@param body     string
---@param headers? table<string,string|number>
---@return Response
function Session:post(url, body, headers)
    return self:request({ method = 'POST', url = url, body = body, headers = headers })
end

--- Perform a PUT request.
---@param url      string
---@param body     string
---@param headers? table<string,string|number>
---@return Response
function Session:put(url, body, headers)
    return self:request({ method = 'PUT', url = url, body = body, headers = headers })
end

--- Perform a PATCH request.
---@param url      string
---@param body     string
---@param headers? table<string,string|number>
---@return Response
function Session:patch(url, body, headers)
    return self:request({ method = 'PATCH', url = url, body = body, headers = headers })
end

--- Perform a DELETE request.
---@param url      string
---@param headers? table<string,string|number>
---@return Response
function Session:delete(url, headers)
    return self:request({ method = 'DELETE', url = url, headers = headers })
end

--- Perform a HEAD request.  `res.body` will always be an empty string.
---@param url      string
---@param headers? table<string,string|number>
---@return Response
function Session:head(url, headers)
    return self:request({ method = 'HEAD', url = url, headers = headers })
end

-- ── Module-level API (shared default session) ──────────────────────────────────

---@type Session|nil
local _default

---@return Session
local function defaultSession()
    if not _default then _default = Session.new() end
    return _default
end

-- ── Public module table ────────────────────────────────────────────────────────

---@class HttpModule
---@field Session  table  `Session` class – instantiate with `Session.new(opts)`
---@field Response table  `Response` class – normally returned by request methods
local M = {
    Session  = Session,
    Response = Response,
}

--- Send a generic HTTP request via the shared default session.
---@param opts HttpRequestOptions
---@return Response
function M.request(opts)
    return defaultSession():request(opts)
end

--- GET via the shared default session.
---@param url      string
---@param headers? table<string,string|number>
---@return Response
function M.get(url, headers)
    return defaultSession():get(url, headers)
end

--- POST via the shared default session.
---@param url      string
---@param body     string
---@param headers? table<string,string|number>
---@return Response
function M.post(url, body, headers)
    return defaultSession():post(url, body, headers)
end

--- PUT via the shared default session.
---@param url      string
---@param body     string
---@param headers? table<string,string|number>
---@return Response
function M.put(url, body, headers)
    return defaultSession():put(url, body, headers)
end

--- PATCH via the shared default session.
---@param url      string
---@param body     string
---@param headers? table<string,string|number>
---@return Response
function M.patch(url, body, headers)
    return defaultSession():patch(url, body, headers)
end

--- DELETE via the shared default session.
---@param url      string
---@param headers? table<string,string|number>
---@return Response
function M.delete(url, headers)
    return defaultSession():delete(url, headers)
end

--- HEAD via the shared default session.
---@param url      string
---@param headers? table<string,string|number>
---@return Response
function M.head(url, headers)
    return defaultSession():head(url, headers)
end

return M
