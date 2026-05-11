# lib/http

A LuaJIT FFI HTTP/HTTPS client for [RedGuides](https://github.com/redguides) [MacroQuest](https://github.com/macroquest/macroquest) Lua scripts.

Talks directly to the Windows **WinHTTP** API — no luasocket, no external DLLs, no dual-static-LuaJIT conflicts.  Works safely inside MQ coroutines.

---

## Installation

Drop the `http/` folder into your `MacroQuest/lua/lib/` directory so the path is:

```
MacroQuest/lua/lib/http/init.lua
```

Then require it from any Lua script:

```lua
local http = require('lib.http')
```

---

## Quick start

```lua
local http = require('lib.http')

-- GET
local res = http.get('https://api.example.com/data')
if res.ok then
    print(res.status)   -- 200
    print(res.body)     -- response body string
end

-- POST with a JSON body
local res = http.post('https://api.example.com/items', '{"name":"foo"}', {
    ['Content-Type'] = 'application/json',
})

-- Any verb via request()
local res = http.request({
    method  = 'PUT',
    url     = 'https://api.example.com/items/1',
    body    = '{"name":"bar"}',
    headers = { ['Content-Type'] = 'application/json' },
    timeout = 10000,   -- ms, overrides session default
})
```

---

## API

### Module-level functions

These all use a shared, lazily-created `Session` under the hood.

| Function | Description |
|---|---|
| `http.get(url, headers?)` | HTTP GET |
| `http.post(url, body, headers?)` | HTTP POST |
| `http.put(url, body, headers?)` | HTTP PUT |
| `http.patch(url, body, headers?)` | HTTP PATCH |
| `http.delete(url, headers?)` | HTTP DELETE |
| `http.head(url, headers?)` | HTTP HEAD |
| `http.request(opts)` | Generic request — see `HttpRequestOptions` below |

**`HttpRequestOptions`**

```lua
{
    method  = 'GET',          -- HTTP verb, default 'GET'
    url     = 'https://...',  -- required
    body    = '',             -- optional request body string
    headers = {},             -- optional table of header-name = value
    timeout = 30000,          -- optional per-request timeout in ms
}
```

---

### Session

Use an explicit `Session` when you want persistent keep-alive connections across multiple requests to the same host, a custom User-Agent, or a non-default timeout.

```lua
local sess = http.Session.new({
    agent   = 'MyBot/1.0',  -- User-Agent (default 'LuaLibHTTP/1.0')
    timeout = 5000,         -- ms (default 30000)
})

local res = sess:get('https://api.example.com/data')
local res = sess:post('https://api.example.com/items', body, headers)
local res = sess:put(url, body, headers)
local res = sess:patch(url, body, headers)
local res = sess:delete(url, headers)
local res = sess:head(url, headers)
local res = sess:request(opts)   -- same HttpRequestOptions as above

sess:close()   -- releases all handles; also called automatically by GC
```

WinHTTP connection handles are cached per `host:port` for the lifetime of the session, so consecutive calls to the same host reuse the connection.

---

### Response

Every request function returns a `Response` object.

| Field / Method | Type | Description |
|---|---|---|
| `res.ok` | `boolean` | `true` when the HTTP exchange completed (any status code) |
| `res.status` | `number\|nil` | HTTP status code; `nil` on network failure |
| `res.body` | `string\|nil` | Response body; `nil` on network failure |
| `res:text()` | `string` | Body as string, or `""` when body is nil |
| `res:header(name)` | `string\|nil` | Case-insensitive single header lookup |
| `res:headers()` | `table<string,string>` | All response headers; keys are lower-cased |
| `res:json()` | `value, err` | JSON-decoded body (see below) |

**`res:header(name)`** — case-insensitive, returns the first matching value:

```lua
local ct = res:header('Content-Type')   -- 'application/json; charset=utf-8'
local ct = res:header('content-type')   -- same result
```

**`res:headers()`** — returns all headers as a flat table with lower-cased keys:

```lua
local hdrs = res:headers()
print(hdrs['content-type'])
print(hdrs['x-request-id'])
```

**`res:json()`** — decodes the body using the first available JSON library in the order: `cjson`, `lib.lawlgames.lg-json`, `dkjson`. Returns `nil, errMsg` on failure:

```lua
local data, err = res:json()
if err then
    print('decode failed:', err)
end
print(data.someField)
```

**`ok` vs HTTP status** — `res.ok` is `true` for any completed exchange, including 4xx/5xx responses. Check `res.status` for the actual HTTP status code:

```lua
local res = http.get('https://api.example.com/missing')
if res.ok and res.status == 404 then
    print('not found')
elseif not res.ok then
    print('network error')
end
```

---

## Timeouts

The default timeout for all operations (DNS resolve, connect, send, receive) is **30 000 ms**.

Set a session-wide default:
```lua
local sess = http.Session.new({ timeout = 5000 })
```

Override per request:
```lua
local res = sess:request({ url = '...', timeout = 2000 })
-- or via module-level:
local res = http.request({ url = '...', timeout = 2000 })
```

---

## Requirements

- MacroQuest with LuaJIT
- Windows (uses `winhttp.dll`, present on all Windows installations)
- A JSON library is only required if you call `res:json()`:
  - `cjson` (recommended from MacroQuest LuaRocks Repo (Use PackageMan to install))

---

## Running the tests

```
/lua run lib/http/tests/test_http
```

The test suite is split into two halves:

- **Unit tests** — purely in-process, no network required. Run always.
- **Integration tests** — real HTTPS requests to [httpbin.org](https://httpbin.org). Run by default; set `SKIP_NETWORK = true` at the top of the file to skip them.

Every test prints the inputs sent and outputs received so failures are easy to diagnose.

---

## License

MIT
