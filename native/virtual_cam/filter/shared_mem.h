// Clean-room MIT shared-memory reader for KoeStream DirectShow Virtual Camera Filter.
// Compatible with UnityCapture's shared-memory contract (UnityCapture_Mutx / Want / Sent / Data).
#pragma once

#include <windows.h>
#include <stdint.h>
#include <string.h>
#include <algorithm>

#pragma pack(push, 1)
struct UnityCaptureHeader {
    DWORD maxSize;
    int width;
    int height;
    int stride;
    int format;     // 0 = FORMAT_UINT8 (RGBA32)
    int resizemode; // 1 = RESIZEMODE_LINEAR
    int mirrormode; // 0 = MIRRORMODE_DISABLED
    int timeout;    // ms
    uint8_t data[1];
};
#pragma pack(pop)

class SharedMemFrameReader {
public:
    SharedMemFrameReader() = default;
    ~SharedMemFrameReader() { close(); }

    SharedMemFrameReader(const SharedMemFrameReader&) = delete;
    SharedMemFrameReader& operator=(const SharedMemFrameReader&) = delete;

    bool ensure_open() {
        if (m_buf) return true;
        m_mutex = OpenMutexW(SYNCHRONIZE | MUTEX_MODIFY_STATE, FALSE, L"UnityCapture_Mutx");
        m_want = OpenEventW(EVENT_MODIFY_STATE, FALSE, L"UnityCapture_Want");
        m_sent = OpenEventW(SYNCHRONIZE, FALSE, L"UnityCapture_Sent");
        m_map = OpenFileMappingW(FILE_MAP_READ, FALSE, L"UnityCapture_Data");
        if (!m_map) {
            close();
            return false;
        }
        m_buf = static_cast<UnityCaptureHeader*>(
            MapViewOfFile(m_map, FILE_MAP_READ, 0, 0, 0)
        );
        if (!m_buf) {
            close();
            return false;
        }
        return true;
    }

    void close() {
        if (m_buf) {
            UnmapViewOfFile(m_buf);
            m_buf = nullptr;
        }
        if (m_map) { CloseHandle(m_map); m_map = nullptr; }
        if (m_sent) { CloseHandle(m_sent); m_sent = nullptr; }
        if (m_want) { CloseHandle(m_want); m_want = nullptr; }
        if (m_mutex) { CloseHandle(m_mutex); m_mutex = nullptr; }
    }

    // Copies the current RGBA32 shared-memory frame into a DirectShow BGRA32 (32bpp) or RGB24 (24bpp) buffer.
    // Returns true if a live frame was copied, false if standby fill should be used.
    bool read_frame(uint8_t* dst, int dst_w, int dst_h, int dst_bits) {
        if (!dst || dst_w <= 0 || dst_h <= 0) return false;
        if (!ensure_open()) return false;

        if (m_want) SetEvent(m_want);

        DWORD wait = WAIT_OBJECT_0;
        if (m_mutex) wait = WaitForSingleObject(m_mutex, 16);

        bool copied = false;
        if (m_buf && m_buf->width > 0 && m_buf->height > 0 && m_buf->format == 0) {
            const int src_w = m_buf->width;
            const int src_h = m_buf->height;
            const int src_stride_px = (m_buf->stride >= src_w) ? m_buf->stride : src_w;
            const size_t needed = static_cast<size_t>(src_stride_px) * static_cast<size_t>(src_h) * 4;
            if (needed <= static_cast<size_t>(m_buf->maxSize)) {
                const uint8_t* src = m_buf->data;
                const int dst_bytes_pp = dst_bits / 8;
                for (int dy = 0; dy < dst_h; ++dy) {
                    const int sy = (src_h == dst_h) ? dy : (dy * src_h / dst_h);
                    const uint8_t* srow = src + static_cast<size_t>(sy) * static_cast<size_t>(src_stride_px) * 4;
                    uint8_t* drow = dst + static_cast<size_t>(dy) * static_cast<size_t>(dst_w) * static_cast<size_t>(dst_bytes_pp);
                    for (int dx = 0; dx < dst_w; ++dx) {
                        const int sx = (src_w == dst_w) ? dx : (dx * src_w / dst_w);
                        const uint8_t* p = srow + sx * 4; // RGBA
                        uint8_t* q = drow + dx * dst_bytes_pp;
                        // DirectShow RGB32/RGB24 expects BGR(A) byte ordering.
                        q[0] = p[2]; // B
                        q[1] = p[1]; // G
                        q[2] = p[0]; // R
                        if (dst_bytes_pp == 4) {
                            q[3] = 255; // A
                        }
                    }
                }
                copied = true;
            }
        }

        if (m_mutex && wait == WAIT_OBJECT_0) {
            ReleaseMutex(m_mutex);
        }
        return copied;
    }

private:
    HANDLE m_mutex = nullptr;
    HANDLE m_want = nullptr;
    HANDLE m_sent = nullptr;
    HANDLE m_map = nullptr;
    UnityCaptureHeader* m_buf = nullptr;
};
