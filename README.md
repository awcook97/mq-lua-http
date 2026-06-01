# lib/http

A LuaJIT FFI HTTP/HTTPS client for [RedGuides](https://github.com/redguides) [MacroQuest](https://github.com/macroquest/macroquest) Lua scripts.

Talks directly to the Windows **WinHTTP** API — no luasocket, no dual-static-LuaJIT conflicts.  Works safely inside MQ coroutines.

It comes in two flavours:

- **`lib.http.async`** — *prefer this.* Non-blocking. The request runs on a real
  OS thread inside a tiny helper DLL while your script `mq.delay()`s, so the game
  **never freezes** while you wait. Requires the prebuilt `http_async.dll`
  (shipped alongside, or build it yourself — see below).
- **`lib.http`** — the original synchronous client. Pure FFI, no DLL, but it
  **blocks the entire client** for the duration of the request. Use it only for
  quick local calls or where a freeze is acceptable.

> ⚠️ **Use the async client unless you have a specific reason not to.** A single
> slow or unreachable host on the sync client will stall MacroQuest (and your
> whole EQ session) until it returns or times out — up to 30 seconds by default.

The two share the same `Response` object, so `:json()`, `:headers()`,
`:header()`, and `:text()` work identically on both.

---

## Installation

Drop the `http/` folder into your `MacroQuest/lua/lib/` directory so the paths are:

```
MacroQuest/lua/lib/http/init.lua          (sync client)
MacroQuest/lua/lib/http/async.lua         (async client)
MacroQuest/lua/lib/http/http_async.dll    (helper DLL the async client loads)
```

`http_async.dll` ships prebuilt. If it's missing or you'd rather compile it
yourself, see [Compiling the DLL yourself](#compiling-the-dll-yourself).

Then require whichever client you want:

```lua
local http = require('lib.http.async')   -- recommended (non-blocking)
local http = require('lib.http')         -- synchronous (blocks the client)
```

---

## Quick start (async — recommended)

```lua
local http = require('lib.http.async')

-- Yield-style: call from inside any MQ script coroutine. Reads like a normal
-- synchronous call, but mq.delay()s under the hood so the game stays responsive.
local res = http.get('https://api.example.com/data')
if res.ok then
    print(res.status)   -- 200
    print(res:text())   -- response body string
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
    timeout = 10000,   -- ms
})
```

### Fire-and-forget / callback style

When you don't want to pause your logic at all, start requests and collect them
later by pumping once per frame from your main loop:

```lua
local http = require('lib.http.async')

http.request_async({ url = 'https://api.example.com/a' }, function(res)
    print('A done:', res.status)
end)
http.request_async({ url = 'https://api.example.com/b' }, function(res)
    print('B done:', res.status)
end)

while running do
    http.pump()        -- fires callbacks for any completed requests
    -- ... your other per-frame work ...
    mq.delay(50)
end
-- http.pending() returns how many requests are still in flight.
```

The async module exposes the same verb helpers as the sync client
(`get`/`post`/`put`/`patch`/`delete`/`head` and `request`), plus
`request_async(opts, cb)`, `pump()`, and `pending()`.

---

## Quick start (sync)

```lua
local http = require('lib.http')

-- Blocks the whole client until the request completes or times out.
local res = http.get('https://api.example.com/data')
if res.ok then
    print(res.status)
    print(res.body)
end
```

The sync client is otherwise identical in API (verbs, `request()`, and the
`Response` object). It also offers an explicit `Session` for keep-alive — see
[Session](#session) below.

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

### Session (sync client only)

`Session` is part of the synchronous `lib.http` client. The async client manages
its own per-request connections, so it has no `Session` type.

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
- The async client additionally needs `http_async.dll` next to `async.lua`
  (shipped prebuilt; or build it yourself, below)
- A JSON library is only required if you call `res:json()`:
  - `cjson` (recommended from MacroQuest LuaRocks Repo (Use PackageMan to install))

---

## Compiling the DLL yourself

`http_async.dll` is a tiny pure-C WinHTTP helper (no LuaJIT linked — it's loaded
via `ffi.load`, not `require`). A prebuilt x64 copy ships in this folder, so most
people never need this. Build it yourself if you've changed `native/http_async.c`
or don't trust the binary.

The source lives in `lib/http/native/` and is cross-compiled from Linux using
**msvc-wine** (the real MSVC toolchain running under Wine), producing a native
x64 Windows DLL.

### Install the toolchain (one time)

You need Wine and Python first (e.g. `sudo apt install wine python3 msitools` on
Debian/Ubuntu), then clone and run [msvc-wine](https://github.com/mstorsjo/msvc-wine):

```bash
git clone https://github.com/mstorsjo/msvc-wine.git
cd msvc-wine
# Downloads the MSVC + Windows SDK packages and unpacks them into ~/opt/msvc.
PYTHONUNBUFFERED=1 ./vsdownload.py --dest ~/opt/msvc
./install.sh ~/opt/msvc
```

This gives you `~/opt/msvc/bin/x64/msvcenv.sh`, which the build script sources.
See the msvc-wine README for license terms — you are downloading Microsoft's
Build Tools, so accept their license accordingly.

### Build

```bash
cd lib/http/native
./build.sh
```

The script compiles `http_async.c` (`/MT`, `/MACHINE:X64`), then copies the DLL
next to `async.lua` and into your MacroQuest lua tree if it finds one. Paths are
overridable via env vars:

```bash
MSVC=~/opt/msvc \
MQ_LUA=~/Games/MacroQuest/lua \
./build.sh
```

| Variable | Default | Purpose |
|---|---|---|
| `MSVC` | `~/opt/msvc` | msvc-wine install (must contain `bin/x64/msvcenv.sh`) |
| `MQ_LUA` | `~/Games/MacroQuest/lua` | MQ lua dir; DLL is copied to `lib/http/` there if present |
| `SRC` | `http_async.c` | C source to compile |
| `OUT` | `<SRC>.dll` | output DLL name |

A correct build prints a verify block where the only dependencies are
`WINHTTP.dll` and `KERNEL32.dll` — **no `lua51.dll`**. If you ever see a LuaJIT
dependency there, the DLL would create a second LuaJIT runtime and crash MQ with
"cannot resume non-suspended coroutine"; don't ship it.

---

## Running the tests

Sync client:

```
/lua run lib/http/tests/test_http
```

Async client:

```
/lua run lib/http/test_async
```

The sync suite is split into two halves:

- **Unit tests** — purely in-process, no network required. Run always.
- **Integration tests** — real HTTPS requests to [httpbin.org](https://httpbin.org). Run by default; set `SKIP_NETWORK = true` at the top of the file to skip them.

The async suite exercises yield-style GET/POST, the failure path, and the
callback API (3 concurrent requests driven by `pump()`), all against httpbin.org.

Every test prints the inputs sent and outputs received so failures are easy to diagnose.

---

## License

MIT
