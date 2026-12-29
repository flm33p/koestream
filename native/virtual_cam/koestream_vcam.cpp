// KoeStream Native Virtual Camera FFI Bridge
// Direct injection into:
// 1. KoeStream Virtual Camera (UnityCapture DirectShow filter) - Recommended, zero-flicker, native RGBA.
// 2. OBS Virtual Camera ("OBSVirtualCamVideo") Shared Memory Queue on Windows (Legacy fallback).

#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <stdio.h>

#if defined(_WIN32)
#define KOESTREAM_EXPORT extern "C" __declspec(dllexport)
#include <windows.h>
#include <shlobj.h>
#include <timeapi.h>
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "winmm.lib")
#else
#define KOESTREAM_EXPORT extern "C" __attribute__((visibility("default")))
#endif

KOESTREAM_EXPORT void koestream_vcam_close();
KOESTREAM_EXPORT int koestream_vcam_open(int width, int height, int fps, int backend_type);
KOESTREAM_EXPORT uint8_t* koestream_vcam_get_input_buffer(int byte_size);
KOESTREAM_EXPORT int koestream_vcam_push_frame(const uint8_t* pixel_data, int src_w, int src_h);
KOESTREAM_EXPORT int koestream_vcam_push_frame_channels(const uint8_t* pixel_data, int src_w, int src_h, int channels);

#define ALIGN_SIZE(size, align) (((size) + (align - 1)) & (~(align - 1)))

enum vcam_backend_type {
    VCAM_BACKEND_OBS = 1,
    VCAM_BACKEND_UNITY_CAPTURE = 2,
};

// ============================================================================
// UnityCapture (KoeStream Virtual Camera) Shared Memory Structures
// ============================================================================

#pragma pack(push, 1)
struct UnityCaptureHeader {
    DWORD maxSize;
    int width;
    int height;
    int stride;
    int format;     // 0 = FORMAT_UINT8 (RGBA32)
    int resizemode; // 1 = RESIZEMODE_LINEAR
    int mirrormode; // 0 = MIRRORMODE_DISABLED
    int timeout;    // 1000 ms
    uint8_t data[1];
};
#pragma pack(pop)

struct UnityCaptureContext {
    HANDLE hMutex;
    HANDLE hWantEvent;
    HANDLE hSentEvent;
    HANDLE hMapFile;
    UnityCaptureHeader* pSharedBuf;
    size_t totalSize;
};

static UnityCaptureContext g_uc = { NULL, NULL, NULL, NULL, NULL, 0 };

// ============================================================================
// OBS Virtual Camera Shared Memory Structures (Legacy Fallback)
// ============================================================================

enum queue_state {
    SHARED_QUEUE_STATE_INVALID = 0,
    SHARED_QUEUE_STATE_STARTING = 1,
    SHARED_QUEUE_STATE_READY = 2,
    SHARED_QUEUE_STATE_STOPPING = 3,
};

#pragma pack(push, 8)
struct queue_header {
    volatile uint32_t write_idx;
    volatile uint32_t read_idx;
    volatile uint32_t state;
    uint32_t offsets[3];
    uint32_t type; // 0 = VIDEO
    uint32_t cx;
    uint32_t cy;
    uint64_t interval; // 100ns units: 10000000ULL / fps
    uint32_t reserved[8];
};
#pragma pack(pop)

struct VcamSharedState {
    int width;
    int height;
    int fps;
    int backend_type;
    bool active;
    bool new_frame_available;
    uint64_t last_frame_time_ms;
    uint64_t last_queue_write_ms;

#if defined(_WIN32)
    HANDLE h_map_file;
    uint8_t* p_shared_mem;
    queue_header* p_header;
    HANDLE h_thread;
    CRITICAL_SECTION cs;
#endif

    uint8_t* standby_nv12;
    uint8_t* latest_nv12;
    size_t nv12_frame_size;

    uint8_t* standby_rgba;
    uint8_t* latest_rgba;
    size_t rgba_frame_size;
    size_t latest_rgba_capacity;
    int latest_w;
    int latest_h;

    uint8_t* input_rgba_buf;
    int input_rgba_capacity;
};

static VcamSharedState g_vcam = {
    1920, 1080, 30, VCAM_BACKEND_UNITY_CAPTURE, false, false, 0, 0,
#if defined(_WIN32)
    NULL, NULL, NULL, NULL, {},
#endif
    NULL, NULL, 0,
    NULL, NULL, 0, 0, 1920, 1080,
    NULL, 0
};

#if defined(_WIN32)
static uint64_t get_current_time_ms() {
    FILETIME ft;
    GetSystemTimeAsFileTime(&ft);
    ULARGE_INTEGER uli;
    uli.LowPart = ft.dwLowDateTime;
    uli.HighPart = ft.dwHighDateTime;
    return uli.QuadPart / 10000ULL; // 100ns to ms
}

static uint64_t get_current_time_100ns() {
    FILETIME ft;
    GetSystemTimeAsFileTime(&ft);
    ULARGE_INTEGER uli;
    uli.LowPart = ft.dwLowDateTime;
    uli.HighPart = ft.dwHighDateTime;
    return uli.QuadPart;
}

// ----------------------------------------------------------------------------
// UnityCapture Registration and Lifetime
// ----------------------------------------------------------------------------

static void ensure_unity_capture_registered() {
    WCHAR dll_path[MAX_PATH] = { 0 };
    WCHAR exe_dir[MAX_PATH] = { 0 };
    GetModuleFileNameW(NULL, exe_dir, MAX_PATH);
    WCHAR* last_slash = wcsrchr(exe_dir, L'\\');
    if (last_slash) *last_slash = L'\0';

    const WCHAR* candidates[] = {
        L"%s\\tools\\vcam\\UnityCaptureFilter64.dll",
        L"%s\\data\\flutter_assets\\tools\\vcam\\UnityCaptureFilter64.dll",
        L"%s\\..\\..\\..\\..\\tools\\vcam\\UnityCaptureFilter64.dll",
        L"tools\\vcam\\UnityCaptureFilter64.dll"
    };

    for (int i = 0; i < 4; i++) {
        WCHAR test_path[MAX_PATH];
        if (wcschr(candidates[i], L'%')) {
            swprintf_s(test_path, MAX_PATH, candidates[i], exe_dir);
        } else {
            wcscpy_s(test_path, MAX_PATH, candidates[i]);
        }
        DWORD attr = GetFileAttributesW(test_path);
        if (attr != INVALID_FILE_ATTRIBUTES && !(attr & FILE_ATTRIBUTE_DIRECTORY)) {
            GetFullPathNameW(test_path, MAX_PATH, dll_path, NULL);
            break;
        }
    }

    if (dll_path[0] == L'\0') {
        GetFullPathNameW(L"tools\\vcam\\UnityCaptureFilter64.dll", MAX_PATH, dll_path, NULL);
    }

    const WCHAR* clsid_str = L"{5C2CD55C-92AD-4999-8666-912BD3E70010}";
    const WCHAR* name = L"KoeStream Virtual Camera";

    // 88 bytes FilterData matching DirectShow Video Input Category specification
    static const uint8_t filter_data[88] = {
        0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x30, 0x70, 0x69, 0x33, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x30, 0x74, 0x79, 0x33, 0x00, 0x00, 0x00, 0x00,
        0x38, 0x00, 0x00, 0x00, 0x48, 0x00, 0x00, 0x00, 0x76, 0x69, 0x64, 0x73, 0x00, 0x00, 0x10, 0x00,
        0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    };

    HKEY hKey;
    WCHAR subkey[256];

    swprintf_s(subkey, 256, L"Software\\Classes\\CLSID\\%s", clsid_str);
    if (RegCreateKeyExW(HKEY_CURRENT_USER, subkey, 0, NULL, 0, KEY_WRITE, NULL, &hKey, NULL) == ERROR_SUCCESS) {
        RegSetValueExW(hKey, NULL, 0, REG_SZ, (const BYTE*)name, (DWORD)((wcslen(name) + 1) * sizeof(WCHAR)));
        RegCloseKey(hKey);
    }

    swprintf_s(subkey, 256, L"Software\\Classes\\CLSID\\%s\\InprocServer32", clsid_str);
    if (RegCreateKeyExW(HKEY_CURRENT_USER, subkey, 0, NULL, 0, KEY_WRITE, NULL, &hKey, NULL) == ERROR_SUCCESS) {
        RegSetValueExW(hKey, NULL, 0, REG_SZ, (const BYTE*)dll_path, (DWORD)((wcslen(dll_path) + 1) * sizeof(WCHAR)));
        const WCHAR* threading = L"Both";
        RegSetValueExW(hKey, L"ThreadingModel", 0, REG_SZ, (const BYTE*)threading, (DWORD)((wcslen(threading) + 1) * sizeof(WCHAR)));
        RegCloseKey(hKey);
    }

    swprintf_s(subkey, 256, L"Software\\Classes\\CLSID\\{860BB310-5D01-11d0-BD3B-00A0C911CE86}\\Instance\\%s", clsid_str);
    if (RegCreateKeyExW(HKEY_CURRENT_USER, subkey, 0, NULL, 0, KEY_WRITE, NULL, &hKey, NULL) == ERROR_SUCCESS) {
        RegSetValueExW(hKey, L"FriendlyName", 0, REG_SZ, (const BYTE*)name, (DWORD)((wcslen(name) + 1) * sizeof(WCHAR)));
        RegSetValueExW(hKey, L"CLSID", 0, REG_SZ, (const BYTE*)clsid_str, (DWORD)((wcslen(clsid_str) + 1) * sizeof(WCHAR)));
        RegSetValueExW(hKey, L"FilterData", 0, REG_BINARY, filter_data, sizeof(filter_data));
        RegCloseKey(hKey);
    }
}

static int unity_capture_open(int width, int height) {
    ensure_unity_capture_registered();

    SECURITY_DESCRIPTOR sd;
    InitializeSecurityDescriptor(&sd, SECURITY_DESCRIPTOR_REVISION);
    SetSecurityDescriptorDacl(&sd, TRUE, NULL, FALSE);
    SECURITY_ATTRIBUTES sa;
    sa.nLength = sizeof(sa);
    sa.lpSecurityDescriptor = &sd;
    sa.bInheritHandle = FALSE;

    g_uc.hMutex = CreateMutexW(&sa, FALSE, L"UnityCapture_Mutx");
    if (!g_uc.hMutex) {
        g_uc.hMutex = OpenMutexW(SYNCHRONIZE | MUTEX_MODIFY_STATE, FALSE, L"UnityCapture_Mutx");
    }

    g_uc.hWantEvent = CreateEventW(&sa, FALSE, FALSE, L"UnityCapture_Want");
    if (!g_uc.hWantEvent) {
        g_uc.hWantEvent = OpenEventW(EVENT_ALL_ACCESS, FALSE, L"UnityCapture_Want");
    }

    g_uc.hSentEvent = CreateEventW(&sa, FALSE, FALSE, L"UnityCapture_Sent");
    if (!g_uc.hSentEvent) {
        g_uc.hSentEvent = OpenEventW(EVENT_ALL_ACCESS, FALSE, L"UnityCapture_Sent");
    }

    size_t max_img_size = 3840 * 2160 * 4 * sizeof(short); // 66,355,200 bytes (4K RGBA)
    g_uc.totalSize = sizeof(UnityCaptureHeader) + max_img_size;

    g_uc.hMapFile = CreateFileMappingW(
        INVALID_HANDLE_VALUE,
        &sa,
        PAGE_READWRITE,
        0,
        (DWORD)g_uc.totalSize,
        L"UnityCapture_Data"
    );
    if (!g_uc.hMapFile) {
        g_uc.hMapFile = OpenFileMappingW(FILE_MAP_ALL_ACCESS, FALSE, L"UnityCapture_Data");
    }
    if (!g_uc.hMapFile) return -1;

    g_uc.pSharedBuf = (UnityCaptureHeader*)MapViewOfFile(g_uc.hMapFile, FILE_MAP_ALL_ACCESS, 0, 0, 0);
    if (!g_uc.pSharedBuf) return -2;

    g_uc.pSharedBuf->maxSize = (DWORD)max_img_size;
    g_uc.pSharedBuf->width = width;
    g_uc.pSharedBuf->height = height;
    g_uc.pSharedBuf->stride = width;
    g_uc.pSharedBuf->format = 0; // FORMAT_UINT8 (RGBA32)
    g_uc.pSharedBuf->resizemode = 1; // RESIZEMODE_LINEAR
    g_uc.pSharedBuf->mirrormode = 0; // MIRRORMODE_DISABLED
    g_uc.pSharedBuf->timeout = 1000;

    // Fill initial standby background (dark navy #12141C with alpha=255)
    uint32_t* px = (uint32_t*)g_uc.pSharedBuf->data;
    uint32_t bg = 0xFF1C1412; // RGBA: 18, 20, 28, 255
    int total_px = width * height;
    for (int i = 0; i < total_px; i++) {
        px[i] = bg;
    }

    // Top & bottom accent cyan bar (#00D2FF: R=0, G=210, B=255, A=255)
    uint32_t cyan = 0xFFFFD200;
    int bar_h = height / 60;
    if (bar_h < 4) bar_h = 4;
    for (int y = 0; y < bar_h; y++) {
        for (int x = 0; x < width; x++) {
            px[y * width + x] = cyan;
            px[(height - 1 - y) * width + x] = cyan;
        }
    }

    SetEvent(g_uc.hSentEvent);
    return 0;
}

static int unity_capture_push_frame(
    const uint8_t* pixel_data,
    int src_w,
    int src_h,
    int channels,
    bool flip_vertical
) {
    if (!g_uc.pSharedBuf || pixel_data == NULL || src_w <= 0 || src_h <= 0) return -1;
    size_t needed_bytes = (size_t)src_w * (size_t)src_h * 4;
    if (needed_bytes > (size_t)g_uc.pSharedBuf->maxSize) return -2;

    DWORD waitRes = WaitForSingleObject(g_uc.hMutex, 50);
    g_uc.pSharedBuf->width = src_w;
    g_uc.pSharedBuf->height = src_h;
    g_uc.pSharedBuf->stride = src_w;
    g_uc.pSharedBuf->format = 0; // FORMAT_UINT8 (RGBA)
    g_uc.pSharedBuf->resizemode = 1;
    g_uc.pSharedBuf->mirrormode = 0;
    g_uc.pSharedBuf->timeout = 1000;

    uint8_t* dst = g_uc.pSharedBuf->data;
    if (channels == 4) {
        if (!flip_vertical) {
            memcpy(dst, pixel_data, needed_bytes);
        } else {
            // DirectShow expects bottom-up DIB row ordering (row 0 in memory = bottom of screen).
            size_t row_bytes = (size_t)src_w * 4;
            for (int y = 0; y < src_h; y++) {
                int dst_y = src_h - 1 - y;
                memcpy(dst + (size_t)dst_y * row_bytes, pixel_data + (size_t)y * row_bytes, row_bytes);
            }
        }
    } else if (channels == 3) {
        for (int y = 0; y < src_h; y++) {
            int dst_y = flip_vertical ? (src_h - 1 - y) : y;
            const uint8_t* s = pixel_data + (size_t)y * (size_t)src_w * 3;
            uint8_t* d = dst + (size_t)dst_y * (size_t)src_w * 4;
            for (int x = 0; x < src_w; x++, s += 3, d += 4) {
                d[0] = s[0];
                d[1] = s[1];
                d[2] = s[2];
                d[3] = 255;
            }
        }
    }

    if (waitRes == WAIT_OBJECT_0) {
        ReleaseMutex(g_uc.hMutex);
    }
    SetEvent(g_uc.hSentEvent);
    return 0;
}

static void unity_capture_close() {
    if (g_uc.pSharedBuf) {
        UnmapViewOfFile(g_uc.pSharedBuf);
        g_uc.pSharedBuf = NULL;
    }
    if (g_uc.hMapFile) {
        CloseHandle(g_uc.hMapFile);
        g_uc.hMapFile = NULL;
    }
    if (g_uc.hMutex) {
        CloseHandle(g_uc.hMutex);
        g_uc.hMutex = NULL;
    }
    if (g_uc.hWantEvent) {
        CloseHandle(g_uc.hWantEvent);
        g_uc.hWantEvent = NULL;
    }
    if (g_uc.hSentEvent) {
        CloseHandle(g_uc.hSentEvent);
        g_uc.hSentEvent = NULL;
    }
}

// ----------------------------------------------------------------------------
// OBS Virtual Camera (Legacy Queue Methods)
// ----------------------------------------------------------------------------

static void write_nv12_to_obs_queue(VcamSharedState* ctx, const uint8_t* nv12_src) {
    if (ctx->p_header == NULL || ctx->p_shared_mem == NULL || nv12_src == NULL) {
        return;
    }

    LONG inc = InterlockedIncrement((volatile LONG*)&ctx->p_header->write_idx);
    uint32_t idx = (uint32_t)((inc - 1) % 3);
    uint32_t offset = ctx->p_header->offsets[idx];
    uint8_t* frame_ptr = ctx->p_shared_mem + offset;

    uint64_t ts = get_current_time_100ns();
    memcpy(frame_ptr, &ts, sizeof(uint64_t));
    memcpy(frame_ptr + 32, nv12_src, ctx->nv12_frame_size);

    InterlockedExchange((volatile LONG*)&ctx->p_header->read_idx, inc);
    InterlockedExchange((volatile LONG*)&ctx->p_header->state, SHARED_QUEUE_STATE_READY);
    ctx->last_queue_write_ms = get_current_time_ms();
}

static const uint8_t g_font5x7[][5] = {
    {0x00, 0x00, 0x00, 0x00, 0x00}, // ' ' (0)
    {0x08, 0x08, 0x08, 0x08, 0x08}, // '-' (1)
    {0x3E, 0x51, 0x49, 0x45, 0x3E}, // '0' (2)
    {0x00, 0x42, 0x7F, 0x40, 0x00}, // '1'
    {0x42, 0x61, 0x51, 0x49, 0x46}, // '2'
    {0x21, 0x41, 0x45, 0x4B, 0x31}, // '3'
    {0x18, 0x14, 0x12, 0x7F, 0x10}, // '4'
    {0x27, 0x45, 0x45, 0x45, 0x39}, // '5'
    {0x3C, 0x4A, 0x49, 0x49, 0x30}, // '6'
    {0x01, 0x71, 0x09, 0x05, 0x03}, // '7'
    {0x36, 0x49, 0x49, 0x49, 0x36}, // '8'
    {0x06, 0x49, 0x49, 0x29, 0x1E}, // '9'
    {0x7E, 0x11, 0x11, 0x11, 0x7E}, // 'A' (12)
    {0x7F, 0x49, 0x49, 0x49, 0x36}, // 'B'
    {0x3E, 0x41, 0x41, 0x41, 0x22}, // 'C'
    {0x7F, 0x41, 0x41, 0x22, 0x1C}, // 'D'
    {0x7F, 0x49, 0x49, 0x49, 0x41}, // 'E'
    {0x7F, 0x09, 0x09, 0x09, 0x01}, // 'F'
    {0x3E, 0x41, 0x49, 0x49, 0x7A}, // 'G'
    {0x7F, 0x08, 0x08, 0x08, 0x7F}, // 'H'
    {0x00, 0x41, 0x7F, 0x41, 0x00}, // 'I'
    {0x20, 0x40, 0x41, 0x3F, 0x01}, // 'J'
    {0x7F, 0x08, 0x14, 0x22, 0x41}, // 'K'
    {0x7F, 0x40, 0x40, 0x40, 0x40}, // 'L'
    {0x7F, 0x02, 0x0C, 0x02, 0x7F}, // 'M'
    {0x7F, 0x04, 0x08, 0x10, 0x7F}, // 'N'
    {0x3E, 0x41, 0x41, 0x41, 0x3E}, // 'O'
    {0x7F, 0x09, 0x09, 0x09, 0x06}, // 'P'
    {0x3E, 0x41, 0x51, 0x21, 0x5E}, // 'Q'
    {0x7F, 0x09, 0x19, 0x29, 0x46}, // 'R'
    {0x46, 0x49, 0x49, 0x49, 0x31}, // 'S'
    {0x01, 0x01, 0x7F, 0x01, 0x01}, // 'T'
    {0x3F, 0x40, 0x40, 0x40, 0x3F}, // 'U'
    {0x1F, 0x20, 0x40, 0x20, 0x1F}, // 'V'
    {0x7F, 0x20, 0x18, 0x20, 0x7F}, // 'W'
    {0x63, 0x14, 0x08, 0x14, 0x63}, // 'X'
    {0x07, 0x08, 0x70, 0x08, 0x07}, // 'Y'
    {0x61, 0x51, 0x49, 0x45, 0x43}, // 'Z'
};

static void draw_char_rgba(uint32_t* buf, int buf_w, int buf_h, char c, int x, int y, int scale, uint32_t color) {
    const uint8_t* cols = NULL;
    if (c >= 'A' && c <= 'Z') cols = g_font5x7[12 + (c - 'A')];
    else if (c >= 'a' && c <= 'z') cols = g_font5x7[12 + (c - 'a')];
    else if (c >= '0' && c <= '9') cols = g_font5x7[2 + (c - '0')];
    else if (c == '-') cols = g_font5x7[1];
    else if (c == ' ') cols = g_font5x7[0];
    else return;

    for (int col = 0; col < 5; col++) {
        uint8_t col_bits = cols[col];
        for (int row = 0; row < 7; row++) {
            if ((col_bits >> row) & 1) {
                for (int dy = 0; dy < scale; dy++) {
                    int py = y + (row * scale) + dy;
                    if (py < 0 || py >= buf_h) continue;
                    for (int dx = 0; dx < scale; dx++) {
                        int px = x + (col * scale) + dx;
                        if (px < 0 || px >= buf_w) continue;
                        buf[py * buf_w + px] = color;
                    }
                }
            }
        }
    }
}

static void draw_string_rgba(uint32_t* buf, int buf_w, int buf_h, const char* str, int x, int y, int scale, uint32_t color) {
    int cur_x = x;
    while (*str) {
        draw_char_rgba(buf, buf_w, buf_h, *str, cur_x, y, scale, color);
        cur_x += (5 + 1) * scale;
        str++;
    }
}

static void create_standby_rgba(int width, int height, uint32_t* dst_rgba) {
    if (!dst_rgba || width <= 0 || height <= 0) return;

    // 1. Dark Midnight background (#0F1015: R=15, G=16, B=21, A=255)
    uint32_t bg = 0xFF15100F;
    int total_px = width * height;
    for (int i = 0; i < total_px; i++) {
        dst_rgba[i] = bg;
    }

    // 2. Top & bottom electric cyan border (#00D2FF: R=0, G=210, B=255, A=255)
    uint32_t cyan = 0xFFFFD200;
    int bar_h = height / 120;
    if (bar_h < 4) bar_h = 4;
    for (int y = 0; y < bar_h; y++) {
        uint32_t* row_top = dst_rgba + y * width;
        uint32_t* row_bot = dst_rgba + (height - 1 - y) * width;
        for (int x = 0; x < width; x++) {
            row_top[x] = cyan;
            row_bot[x] = cyan;
        }
    }

    // 3. Centered Status Card
    int card_w = width / 2;
    if (card_w < 380) card_w = 380;
    if (card_w > width - 40) card_w = width - 40;

    int card_h = height / 6;
    if (card_h < 90) card_h = 90;
    if (card_h > height - 40) card_h = height - 40;

    int card_x = (width - card_w) / 2;
    int card_y = (height - card_h) / 2;

    uint32_t card_bg = 0xFF241B18; // #181B24
    uint32_t card_border = 0xFF44332E; // #2E3344

    for (int y = card_y; y < card_y + card_h; y++) {
        uint32_t* row = dst_rgba + y * width;
        for (int x = card_x; x < card_x + card_w; x++) {
            if (y == card_y || y == card_y + card_h - 1 || x == card_x || x == card_x + card_w - 1) {
                row[x] = card_border;
            } else {
                row[x] = card_bg;
            }
        }
    }

    // Accent line at top of card
    for (int x = card_x; x < card_x + card_w; x++) {
        dst_rgba[card_y * width + x] = cyan;
        if (card_y + 1 < height) dst_rgba[(card_y + 1) * width + x] = cyan;
    }

    // 4. Glowing dot indicator (Acid Lime: #A3E635 / RGBA: 163, 230, 53, 255)
    uint32_t dot_color = 0xFF35E6A3;
    int dot_cx = card_x + 36;
    int dot_cy = card_y + (card_h / 2);
    int dot_r = 7;
    for (int dy = -dot_r; dy <= dot_r; dy++) {
        int py = dot_cy + dy;
        if (py < 0 || py >= height) continue;
        for (int dx = -dot_r; dx <= dot_r; dx++) {
            if (dx * dx + dy * dy <= dot_r * dot_r) {
                int px = dot_cx + dx;
                if (px >= 0 && px < width) {
                    dst_rgba[py * width + px] = dot_color;
                }
            }
        }
    }

    // 5. Text: "KOESTREAM" and "STANDBY"
    int text_scale_title = (width >= 1280) ? 3 : 2;
    int text_scale_sub = (width >= 1280) ? 2 : 1;
    int title_x = dot_cx + 24;
    int title_y = dot_cy - (7 * text_scale_title) - 4;
    int sub_y = dot_cy + 4;

    draw_string_rgba(dst_rgba, width, height, "KOESTREAM", title_x, title_y, text_scale_title, 0xFFFFFFFF);
    draw_string_rgba(dst_rgba, width, height, "STANDBY", title_x, sub_y, text_scale_sub, 0xFF9E8F8A);
}

static void convert_rgb_to_nv12(
    const uint8_t* src, int src_w, int src_h, int channels,
    uint8_t* dst_nv12, int dst_w, int dst_h
) {
    if (channels != 3 && channels != 4) channels = 4;

    uint8_t* y_plane = dst_nv12;
    uint8_t* uv_plane = dst_nv12 + (dst_w * dst_h);

    const bool same_res = (src_w == dst_w && src_h == dst_h);

    for (int dy = 0; dy < dst_h; dy++) {
        int sy = same_res ? dy : (dy * src_h / dst_h);
        const uint8_t* src_row = src + (sy * src_w * channels);
        uint8_t* y_dst_row = y_plane + (dy * dst_w);

        for (int dx = 0; dx < dst_w; dx++) {
            int sx = same_res ? dx : (dx * src_w / dst_w);
            const uint8_t* pixel = src_row + (sx * channels);
            int r = pixel[0];
            int g = pixel[1];
            int b = pixel[2];

            int y = ((66 * r + 129 * g + 25 * b + 128) >> 8) + 16;
            y_dst_row[dx] = (uint8_t)(y < 0 ? 0 : (y > 255 ? 255 : y));
        }
    }

    for (int dy = 0; dy < dst_h; dy += 2) {
        int sy = same_res ? dy : (dy * src_h / dst_h);
        const uint8_t* src_row = src + (sy * src_w * channels);
        uint8_t* uv_dst_row = uv_plane + ((dy / 2) * dst_w);

        for (int dx = 0; dx < dst_w; dx += 2) {
            int sx = same_res ? dx : (dx * src_w / dst_w);
            const uint8_t* pixel = src_row + (sx * channels);
            int r = pixel[0];
            int g = pixel[1];
            int b = pixel[2];

            int u = ((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128;
            int v = ((112 * r - 94 * g - 18 * b + 128) >> 8) + 128;

            uv_dst_row[dx] = (uint8_t)(u < 0 ? 0 : (u > 255 ? 255 : u));
            uv_dst_row[dx + 1] = (uint8_t)(v < 0 ? 0 : (v > 255 ? 255 : v));
        }
    }
}

static DWORD WINAPI vcam_keepalive_worker(LPVOID lpParam) {
    VcamSharedState* ctx = (VcamSharedState*)lpParam;
    timeBeginPeriod(1);

    while (ctx->active) {
        Sleep(40);
        if (!ctx->active) break;

        EnterCriticalSection(&ctx->cs);
        uint64_t now_ms = get_current_time_ms();

        // If no frame pushed in the last 250ms, keep the virtual camera alive
        if (now_ms >= ctx->last_queue_write_ms && (now_ms - ctx->last_queue_write_ms >= 250)) {
            bool has_recent_live = ctx->new_frame_available &&
                                   now_ms >= ctx->last_frame_time_ms &&
                                   (now_ms - ctx->last_frame_time_ms <= 2000);

            if (ctx->backend_type == VCAM_BACKEND_UNITY_CAPTURE) {
                const bool use_live = has_recent_live && ctx->latest_rgba != NULL;
                const uint8_t* src_rgba = use_live ? ctx->latest_rgba : ctx->standby_rgba;
                const int frame_w = use_live ? ctx->latest_w : ctx->width;
                const int frame_h = use_live ? ctx->latest_h : ctx->height;
                if (src_rgba != NULL) {
                    unity_capture_push_frame(src_rgba, frame_w, frame_h, 4, false);
                    ctx->last_queue_write_ms = now_ms;
                }
            } else {
                const uint8_t* src_nv12 = (has_recent_live && ctx->latest_nv12 != NULL)
                    ? ctx->latest_nv12
                    : ctx->standby_nv12;
                if (src_nv12 != NULL) {
                    write_nv12_to_obs_queue(ctx, src_nv12);
                    ctx->last_queue_write_ms = now_ms;
                }
            }
        }
        LeaveCriticalSection(&ctx->cs);
    }
    timeEndPeriod(1);
    return 0;
}

static void sync_obs_virtualcam_config(int width, int height, int fps) {
    WCHAR appdata[MAX_PATH];
    if (SUCCEEDED(SHGetFolderPathW(NULL, CSIDL_APPDATA, NULL, 0, appdata))) {
        WCHAR file_path[MAX_PATH];
        swprintf_s(file_path, MAX_PATH, L"%s\\obs-virtualcam.txt", appdata);
        HANDLE h_file = CreateFileW(file_path, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
        if (h_file != INVALID_HANDLE_VALUE) {
            char buffer[64];
            uint64_t interval = fps > 0 ? (10000000ULL / (uint64_t)fps) : 333333ULL;
            int len = snprintf(buffer, sizeof(buffer), "%ux%ux%llu", (unsigned int)width, (unsigned int)height, (unsigned long long)interval);
            if (len > 0) {
                DWORD written = 0;
                WriteFile(h_file, buffer, (DWORD)len, &written, NULL);
            }
            CloseHandle(h_file);
        }
    }
}
#endif

// ============================================================================
// Public C-FFI Export Functions
// ============================================================================

KOESTREAM_EXPORT uint8_t* koestream_vcam_get_input_buffer(int byte_size) {
    if (byte_size <= 0) return NULL;
    if (g_vcam.input_rgba_buf == NULL || g_vcam.input_rgba_capacity < byte_size) {
        if (g_vcam.input_rgba_buf != NULL) {
            free(g_vcam.input_rgba_buf);
        }
        g_vcam.input_rgba_buf = (uint8_t*)malloc((size_t)byte_size);
        g_vcam.input_rgba_capacity = g_vcam.input_rgba_buf != NULL ? byte_size : 0;
    }
    return g_vcam.input_rgba_buf;
}

KOESTREAM_EXPORT int koestream_vcam_open(int width, int height, int fps, int backend_type) {
#if defined(_WIN32)
    int target_w = width > 0 ? width : 1920;
    int target_h = height > 0 ? height : 1080;
    int target_fps = fps > 0 ? fps : 30;

    // Default backend_type is 2 (UnityCapture / KoeStream Virtual Camera)
    if (backend_type <= 0) backend_type = VCAM_BACKEND_UNITY_CAPTURE;

    if (g_vcam.active && g_vcam.backend_type == backend_type && g_vcam.width == target_w && g_vcam.height == target_h) {
        g_vcam.fps = target_fps;
        return 0;
    }

    if (g_vcam.active) {
        koestream_vcam_close();
    }

    g_vcam.width = target_w;
    g_vcam.height = target_h;
    g_vcam.fps = target_fps;
    g_vcam.backend_type = backend_type;

    InitializeCriticalSection(&g_vcam.cs);

    g_vcam.rgba_frame_size = (size_t)(g_vcam.width * g_vcam.height * 4);
    g_vcam.nv12_frame_size = (size_t)(g_vcam.width * g_vcam.height * 3 / 2);

    g_vcam.standby_rgba = (uint8_t*)malloc(g_vcam.rgba_frame_size);
    g_vcam.latest_rgba = (uint8_t*)malloc(g_vcam.rgba_frame_size);
    g_vcam.latest_rgba_capacity = g_vcam.latest_rgba ? g_vcam.rgba_frame_size : 0;
    g_vcam.latest_w = g_vcam.width;
    g_vcam.latest_h = g_vcam.height;
    g_vcam.standby_nv12 = (uint8_t*)malloc(g_vcam.nv12_frame_size);
    g_vcam.latest_nv12 = (uint8_t*)malloc(g_vcam.nv12_frame_size);

    if (g_vcam.standby_rgba != NULL) {
        create_standby_rgba(g_vcam.width, g_vcam.height, (uint32_t*)g_vcam.standby_rgba);
        if (g_vcam.standby_nv12 != NULL) {
            convert_rgb_to_nv12(g_vcam.standby_rgba, g_vcam.width, g_vcam.height, 4,
                                g_vcam.standby_nv12, g_vcam.width, g_vcam.height);
            if (g_vcam.latest_nv12 != NULL) {
                memcpy(g_vcam.latest_nv12, g_vcam.standby_nv12, g_vcam.nv12_frame_size);
            }
        }
        // DirectShow in Windows expects bottom-up DIB row ordering (line 0 in memory = bottom of screen).
        // Vertically flip standby_rgba so it displays right-side up in DirectShow (Zoom, Meet, OBS, Discord).
        uint32_t* pRgba = (uint32_t*)g_vcam.standby_rgba;
        for (int y = 0; y < g_vcam.height / 2; y++) {
            uint32_t* row_top = pRgba + y * g_vcam.width;
            uint32_t* row_bot = pRgba + (g_vcam.height - 1 - y) * g_vcam.width;
            for (int x = 0; x < g_vcam.width; x++) {
                uint32_t tmp = row_top[x];
                row_top[x] = row_bot[x];
                row_bot[x] = tmp;
            }
        }
        if (g_vcam.latest_rgba != NULL) {
            memcpy(g_vcam.latest_rgba, g_vcam.standby_rgba, g_vcam.rgba_frame_size);
        }
    }

    if (backend_type == VCAM_BACKEND_UNITY_CAPTURE) {
        int res = unity_capture_open(target_w, target_h);
        if (res == 0) {
            if (g_vcam.standby_rgba != NULL) {
                unity_capture_push_frame(g_vcam.standby_rgba, target_w, target_h, 4, false);
            }
            g_vcam.active = true;
            g_vcam.new_frame_available = false;
            g_vcam.last_frame_time_ms = get_current_time_ms();
            g_vcam.last_queue_write_ms = get_current_time_ms();
            g_vcam.h_thread = CreateThread(NULL, 0, vcam_keepalive_worker, &g_vcam, 0, NULL);
            return 0;
        }
    }

    // Backend 1: OBS Virtual Camera Shared Memory fallback
    sync_obs_virtualcam_config(target_w, target_h, target_fps);
    g_vcam.nv12_frame_size = (size_t)(g_vcam.width * g_vcam.height * 3 / 2);

    size_t header_size = ALIGN_SIZE(sizeof(queue_header), 32);
    size_t slot_size = ALIGN_SIZE(32 + g_vcam.nv12_frame_size, 32);
    size_t total_shm_size = header_size + (slot_size * 3);

    SECURITY_DESCRIPTOR sd;
    InitializeSecurityDescriptor(&sd, SECURITY_DESCRIPTOR_REVISION);
    SetSecurityDescriptorDacl(&sd, TRUE, NULL, FALSE);
    SECURITY_ATTRIBUTES sa;
    sa.nLength = sizeof(sa);
    sa.lpSecurityDescriptor = &sd;
    sa.bInheritHandle = FALSE;

    g_vcam.h_map_file = CreateFileMappingW(
        INVALID_HANDLE_VALUE,
        &sa,
        PAGE_READWRITE,
        0,
        (DWORD)total_shm_size,
        L"OBSVirtualCamVideo"
    );

    if (g_vcam.h_map_file == NULL) {
        g_vcam.h_map_file = OpenFileMappingW(FILE_MAP_ALL_ACCESS, FALSE, L"OBSVirtualCamVideo");
    }

    if (g_vcam.h_map_file == NULL) {
        DeleteCriticalSection(&g_vcam.cs);
        return -1;
    }

    g_vcam.p_shared_mem = (uint8_t*)MapViewOfFile(
        g_vcam.h_map_file,
        FILE_MAP_ALL_ACCESS,
        0,
        0,
        total_shm_size
    );

    if (g_vcam.p_shared_mem == NULL) {
        CloseHandle(g_vcam.h_map_file);
        g_vcam.h_map_file = NULL;
        DeleteCriticalSection(&g_vcam.cs);
        return -2;
    }

    g_vcam.p_header = (queue_header*)g_vcam.p_shared_mem;
    memset(g_vcam.p_shared_mem, 0, total_shm_size);

    g_vcam.p_header->write_idx = 0;
    g_vcam.p_header->read_idx = 0;
    g_vcam.p_header->state = SHARED_QUEUE_STATE_STARTING;
    g_vcam.p_header->type = 0; // VIDEO
    g_vcam.p_header->cx = (uint32_t)g_vcam.width;
    g_vcam.p_header->cy = (uint32_t)g_vcam.height;
    g_vcam.p_header->interval = 10000000ULL / (uint64_t)g_vcam.fps;

    for (int i = 0; i < 3; i++) {
        g_vcam.p_header->offsets[i] = (uint32_t)(header_size + (i * slot_size));
    }

    if (g_vcam.standby_nv12 != NULL) {
        write_nv12_to_obs_queue(&g_vcam, g_vcam.standby_nv12);
        write_nv12_to_obs_queue(&g_vcam, g_vcam.standby_nv12);
        write_nv12_to_obs_queue(&g_vcam, g_vcam.standby_nv12);
    }

    g_vcam.active = true;
    g_vcam.new_frame_available = false;
    g_vcam.last_frame_time_ms = get_current_time_ms();

    g_vcam.h_thread = CreateThread(NULL, 0, vcam_keepalive_worker, &g_vcam, 0, NULL);
    return 0;
#else
    return 0;
#endif
}

KOESTREAM_EXPORT int koestream_vcam_push_frame_channels(
    const uint8_t* pixel_data, int src_w, int src_h, int channels
) {
#if defined(_WIN32)
    if (!g_vcam.active || pixel_data == NULL || src_w <= 0 || src_h <= 0) {
        return -1;
    }

    uint64_t now_ms = get_current_time_ms();
    EnterCriticalSection(&g_vcam.cs);
    g_vcam.new_frame_available = true;
    g_vcam.last_frame_time_ms = now_ms;
    g_vcam.last_queue_write_ms = now_ms;

    if (g_vcam.backend_type == VCAM_BACKEND_UNITY_CAPTURE) {
        int res = 0;
        if (channels == 4) {
            size_t needed = (size_t)src_w * (size_t)src_h * 4;
            if (needed > 0 && needed <= (size_t)(3840 * 2160 * 4)) {
                if (g_vcam.latest_rgba == NULL || g_vcam.latest_rgba_capacity < needed) {
                    uint8_t* grown = (uint8_t*)realloc(g_vcam.latest_rgba, needed);
                    if (grown != NULL) {
                        g_vcam.latest_rgba = grown;
                        g_vcam.latest_rgba_capacity = needed;
                    }
                }
                if (g_vcam.latest_rgba != NULL && g_vcam.latest_rgba_capacity >= needed) {
                    size_t row_bytes = (size_t)src_w * 4;
                    for (int y = 0; y < src_h; y++) {
                        int dst_y = src_h - 1 - y;
                        memcpy(
                            g_vcam.latest_rgba + (size_t)dst_y * row_bytes,
                            pixel_data + (size_t)y * row_bytes,
                            row_bytes
                        );
                    }
                    g_vcam.latest_w = src_w;
                    g_vcam.latest_h = src_h;
                    res = unity_capture_push_frame(g_vcam.latest_rgba, src_w, src_h, 4, false);
                    LeaveCriticalSection(&g_vcam.cs);
                    return res;
                }
            }
        }
        res = unity_capture_push_frame(pixel_data, src_w, src_h, channels, true);
        LeaveCriticalSection(&g_vcam.cs);
        return res;
    }

    if (g_vcam.p_header == NULL || g_vcam.p_shared_mem == NULL || g_vcam.latest_nv12 == NULL) {
        LeaveCriticalSection(&g_vcam.cs);
        return -1;
    }

    convert_rgb_to_nv12(
        pixel_data, src_w, src_h, channels > 0 ? channels : 4,
        g_vcam.latest_nv12, g_vcam.width, g_vcam.height
    );

    write_nv12_to_obs_queue(&g_vcam, g_vcam.latest_nv12);

    LeaveCriticalSection(&g_vcam.cs);
    return 0;
#else
    return 0;
#endif
}

KOESTREAM_EXPORT int koestream_vcam_push_frame(const uint8_t* pixel_data, int src_w, int src_h) {
    return koestream_vcam_push_frame_channels(pixel_data, src_w, src_h, 4);
}

KOESTREAM_EXPORT void koestream_vcam_close() {
#if defined(_WIN32)
    if (!g_vcam.active) return;
    g_vcam.active = false;

    if (g_vcam.h_thread != NULL) {
        WaitForSingleObject(g_vcam.h_thread, 500);
        CloseHandle(g_vcam.h_thread);
        g_vcam.h_thread = NULL;
    }

    EnterCriticalSection(&g_vcam.cs);

    if (g_vcam.backend_type == VCAM_BACKEND_UNITY_CAPTURE) {
        if (g_vcam.standby_rgba != NULL) {
            unity_capture_push_frame(g_vcam.standby_rgba, g_vcam.width, g_vcam.height, 4, false);
        }
        unity_capture_close();
    } else {
        if (g_vcam.p_header != NULL) {
            InterlockedExchange((volatile LONG*)&g_vcam.p_header->state, SHARED_QUEUE_STATE_STOPPING);
        }
        if (g_vcam.p_shared_mem != NULL) {
            UnmapViewOfFile(g_vcam.p_shared_mem);
            g_vcam.p_shared_mem = NULL;
            g_vcam.p_header = NULL;
        }
        if (g_vcam.h_map_file != NULL) {
            CloseHandle(g_vcam.h_map_file);
            g_vcam.h_map_file = NULL;
        }
    }

    if (g_vcam.standby_nv12 != NULL) {
        free(g_vcam.standby_nv12);
        g_vcam.standby_nv12 = NULL;
    }
    if (g_vcam.latest_nv12 != NULL) {
        free(g_vcam.latest_nv12);
        g_vcam.latest_nv12 = NULL;
    }
    if (g_vcam.standby_rgba != NULL) {
        free(g_vcam.standby_rgba);
        g_vcam.standby_rgba = NULL;
    }
    if (g_vcam.latest_rgba != NULL) {
        free(g_vcam.latest_rgba);
        g_vcam.latest_rgba = NULL;
        g_vcam.latest_rgba_capacity = 0;
    }
    if (g_vcam.input_rgba_buf != NULL) {
        free(g_vcam.input_rgba_buf);
        g_vcam.input_rgba_buf = NULL;
        g_vcam.input_rgba_capacity = 0;
    }
    LeaveCriticalSection(&g_vcam.cs);
    DeleteCriticalSection(&g_vcam.cs);
#endif
}
