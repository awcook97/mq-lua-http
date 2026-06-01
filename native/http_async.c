/* http_async.c — non-blocking WinHTTP helper for MQ Lua (pure C ABI, no LuaJIT).
 * Loaded from Lua via ffi.load(). All blocking I/O runs on a worker thread;
 * Lua polls http_async_poll() until it returns non-zero. */
#include <windows.h>
#include <winhttp.h>
#include <stdlib.h>
#include <string.h>

#define ST_PENDING 0
#define ST_DONE    1
#define ST_FAILED  (-1)

typedef struct {
    wchar_t *method, *host, *path, *headers;
    int      port, secure, timeout_ms, body_len;
    char    *body;

    volatile LONG state;
    int     status, resp_body_len;
    char   *resp_body, *resp_headers;
    HANDLE  thread;
} http_ctx;

static wchar_t *to_wide(const char *s) {
    if (!s) return NULL;
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
    wchar_t *w = (wchar_t *)malloc(sizeof(wchar_t) * (n > 0 ? n : 1));
    if (n > 0) MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n); else w[0] = 0;
    return w;
}

static DWORD WINAPI worker(LPVOID p) {
    http_ctx *c = (http_ctx *)p;
    HINTERNET hS = NULL, hC = NULL, hR = NULL;
    BOOL ok = FALSE;

    hS = WinHttpOpen(L"LuaLibHTTP/1.0", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                     WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!hS) goto done;
    if (c->timeout_ms > 0)
        WinHttpSetTimeouts(hS, c->timeout_ms, c->timeout_ms, c->timeout_ms, c->timeout_ms);

    hC = WinHttpConnect(hS, c->host, (INTERNET_PORT)c->port, 0);
    if (!hC) goto done;

    hR = WinHttpOpenRequest(hC, c->method, c->path, NULL, WINHTTP_NO_REFERER,
                            WINHTTP_DEFAULT_ACCEPT_TYPES,
                            c->secure ? WINHTTP_FLAG_SECURE : 0);
    if (!hR) goto done;

    if (c->headers && c->headers[0])
        WinHttpAddRequestHeaders(hR, c->headers, (DWORD)-1, WINHTTP_ADDREQ_FLAG_ADD);

    ok = WinHttpSendRequest(hR, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                            (LPVOID)(c->body_len > 0 ? c->body : NULL),
                            (DWORD)c->body_len, (DWORD)c->body_len, 0);
    if (!ok) goto done;
    ok = WinHttpReceiveResponse(hR, NULL);
    if (!ok) goto done;

    { /* status code */
        DWORD code = 0, sz = sizeof(code);
        WinHttpQueryHeaders(hR, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                            WINHTTP_HEADER_NAME_BY_INDEX, &code, &sz,
                            WINHTTP_NO_HEADER_INDEX);
        c->status = (int)code;
    }
    { /* raw CRLF headers (wide → utf-8) */
        DWORD hsz = 0;
        WinHttpQueryHeaders(hR, WINHTTP_QUERY_RAW_HEADERS_CRLF,
                            WINHTTP_HEADER_NAME_BY_INDEX, NULL, &hsz,
                            WINHTTP_NO_HEADER_INDEX);
        if (hsz > 0) {
            wchar_t *wh = (wchar_t *)malloc(hsz);
            if (WinHttpQueryHeaders(hR, WINHTTP_QUERY_RAW_HEADERS_CRLF,
                                    WINHTTP_HEADER_NAME_BY_INDEX, wh, &hsz,
                                    WINHTTP_NO_HEADER_INDEX)) {
                int need = WideCharToMultiByte(CP_UTF8, 0, wh, -1, NULL, 0, NULL, NULL);
                c->resp_headers = (char *)malloc(need > 0 ? need : 1);
                if (need > 0) WideCharToMultiByte(CP_UTF8, 0, wh, -1, c->resp_headers,
                                                  need, NULL, NULL);
                else c->resp_headers[0] = 0;
            }
            free(wh);
        }
    }
    { /* body */
        size_t cap = 8192, len = 0;
        char *buf = (char *)malloc(cap);
        for (;;) {
            DWORD avail = 0;
            if (!WinHttpQueryDataAvailable(hR, &avail) || avail == 0) break;
            if (len + avail + 1 > cap) {
                while (len + avail + 1 > cap) cap *= 2;
                buf = (char *)realloc(buf, cap);
            }
            DWORD got = 0;
            if (!WinHttpReadData(hR, buf + len, avail, &got) || got == 0) break;
            len += got;
        }
        buf[len] = 0;
        c->resp_body = buf;
        c->resp_body_len = (int)len;
    }
    ok = TRUE;

done:
    if (hR) WinHttpCloseHandle(hR);
    if (hC) WinHttpCloseHandle(hC);
    if (hS) WinHttpCloseHandle(hS);
    MemoryBarrier();
    InterlockedExchange(&c->state, ok ? ST_DONE : ST_FAILED);
    return 0;
}

__declspec(dllexport)
void *http_async_start(const char *method, const char *host, int port,
                       const char *path, int secure, const char *body,
                       int body_len, const char *headers, int timeout_ms) {
    http_ctx *c = (http_ctx *)calloc(1, sizeof(http_ctx));
    if (!c) return NULL;
    c->method     = to_wide(method && method[0] ? method : "GET");
    c->host       = to_wide(host ? host : "");
    c->port       = port;
    c->path       = to_wide(path && path[0] ? path : "/");
    c->secure     = secure;
    c->timeout_ms = timeout_ms;
    if (body && body_len > 0) {
        c->body = (char *)malloc(body_len);
        memcpy(c->body, body, body_len);
        c->body_len = body_len;
    }
    c->headers = (headers && headers[0]) ? to_wide(headers) : NULL;
    c->state   = ST_PENDING;
    c->thread  = CreateThread(NULL, 0, worker, c, 0, NULL);
    if (!c->thread) InterlockedExchange(&c->state, ST_FAILED);
    return c;
}

__declspec(dllexport) int http_async_poll(void *h) {
    if (!h) return ST_FAILED;
    LONG s = InterlockedCompareExchange(&((http_ctx *)h)->state, 0, 0);
    if (s != ST_PENDING) MemoryBarrier();
    return (int)s;
}
__declspec(dllexport) int   http_async_status(void *h)   { return h ? ((http_ctx *)h)->status : 0; }
__declspec(dllexport) const char *http_async_body(void *h)    { return h ? ((http_ctx *)h)->resp_body : NULL; }
__declspec(dllexport) int   http_async_body_len(void *h) { return h ? ((http_ctx *)h)->resp_body_len : 0; }
__declspec(dllexport) const char *http_async_headers(void *h) { return h ? ((http_ctx *)h)->resp_headers : NULL; }

__declspec(dllexport) void http_async_free(void *h) {
    if (!h) return;
    http_ctx *c = (http_ctx *)h;
    if (c->thread) { WaitForSingleObject(c->thread, INFINITE); CloseHandle(c->thread); }
    free(c->method); free(c->host); free(c->path); free(c->headers);
    free(c->body); free(c->resp_body); free(c->resp_headers);
    free(c);
}
