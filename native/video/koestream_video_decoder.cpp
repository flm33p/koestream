// KoeStream Native Windows Media Foundation (WMF) Low-Latency Video Decoder
// Decodes H.264 (AVC) and H.265 (HEVC) NAL units in C++ and injects decoded frames
// directly into KoeStream Virtual Camera (UnityCapture / OBS Shared Memory) with
// zero Flutter UI screenshot overhead.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <mutex>
#if defined(_M_X64) || defined(__SSE2__)
#include <emmintrin.h>
#endif

#if defined(_WIN32)
#define KOESTREAM_EXPORT extern "C" __declspec(dllexport)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mftransform.h>
#include <mferror.h>
#include <codecapi.h>
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "mfplat.lib")
#pragma comment(lib, "mfuuid.lib")
#else
#define KOESTREAM_EXPORT extern "C" __attribute__((visibility("default")))
#endif

// Forward declaration to direct C++ Virtual Camera injection in koestream_vcam.cpp
extern "C" int koestream_vcam_push_frame_channels(
    const uint8_t* pixel_data,
    int src_w,
    int src_h,
    int channels
);

KOESTREAM_EXPORT int koestream_vdec_init(int codec_id, int width, int height, int fps);
KOESTREAM_EXPORT int koestream_vdec_is_codec_supported(int codec_id);
KOESTREAM_EXPORT void koestream_vdec_set_rotation(int quarter_turns);
KOESTREAM_EXPORT void koestream_vdec_set_mirror(int mirror_horizontal);
KOESTREAM_EXPORT uint8_t* koestream_vdec_get_input_buffer(int byte_size);
KOESTREAM_EXPORT int koestream_vdec_decode_nalu(
    const uint8_t* nalu_bytes,
    int nalu_len,
    int64_t timestamp_us,
    int push_to_vcam
);
KOESTREAM_EXPORT const uint8_t* koestream_vdec_get_rgba_frame(int* out_width, int* out_height);
KOESTREAM_EXPORT const uint8_t* koestream_vdec_get_rgba_frame_ptr();
KOESTREAM_EXPORT int koestream_vdec_get_width();
KOESTREAM_EXPORT int koestream_vdec_get_height();
KOESTREAM_EXPORT void koestream_vdec_close();

#if defined(_WIN32)

// AV1 FourCC: 'AV01' = 0x31305641
static const GUID KOESTREAM_MFVideoFormat_AV1 = {
    0x31305641, 0x0000, 0x0010, { 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71 }
};

struct WmfDecoderState {
    bool mf_started;
    bool active;
    int codec_id; // 0 = H264, 1 = H265/HEVC, 2 = AV1
    int width;          // Visible active width (e.g. 1920)
    int height;         // Visible active height (e.g. 1080)
    int buffer_width;   // Stride / buffer allocated width (e.g. 1920)
    int buffer_height;  // Stride / buffer allocated height (e.g. 1088)
    int fps;
    int rotation_quarter_turns; // 0 = 0° (Landscape/horizontal default), 1 = 90° CW, 2 = 180°, 3 = 270° CW
    int mirror_horizontal;      // 0 = normal, 1 = horizontally mirrored
    IMFTransform* p_decoder;
    uint8_t* rgba_buf;
    size_t rgba_capacity;
    uint8_t* rotated_rgba_buf;
    size_t rotated_rgba_capacity;
    uint8_t* annexb_scratch;
    size_t annexb_capacity;
    uint8_t* input_nalu_buf;
    size_t input_nalu_capacity;
    bool has_decoded_frame;
    bool got_keyframe;
};

static std::mutex g_vdec_mutex;
static WmfDecoderState g_vdec = {
    false, false, 0, 1920, 1080, 1920, 1080, 30, 0, 0, NULL, NULL, 0, NULL, 0, NULL, 0, NULL, 0, false, false
};

static void inspect_annexb_nalus(
    int codec_id,
    const uint8_t* data,
    DWORD len,
    bool* has_config,
    bool* has_idr
) {
    *has_config = false;
    *has_idr = false;
    if (codec_id == 2) {
        // AV1 uses raw OBUs; let WMF inspect them directly.
        *has_config = true;
        *has_idr = true;
        return;
    }
    if (!data || len < 4) return;
    DWORD i = 0;
    while (i + 3 < len) {
        DWORD start_code_len = 0;
        if (data[i] == 0x00 && data[i + 1] == 0x00 && data[i + 2] == 0x01) {
            start_code_len = 3;
        } else if (i + 4 < len && data[i] == 0x00 && data[i + 1] == 0x00 && data[i + 2] == 0x00 && data[i + 3] == 0x01) {
            start_code_len = 4;
        }
        if (start_code_len > 0) {
            DWORD hdr_pos = i + start_code_len;
            if (hdr_pos < len) {
                uint8_t b = data[hdr_pos];
                if (codec_id == 0) {
                    uint8_t nal_type = b & 0x1F;
                    if (nal_type == 7 || nal_type == 8) *has_config = true;
                    if (nal_type == 5) *has_idr = true;
                } else if (codec_id == 1) {
                    uint8_t nal_type = (b >> 1) & 0x3F;
                    if (nal_type == 32 || nal_type == 33 || nal_type == 34) *has_config = true;
                    if (nal_type == 19 || nal_type == 20 || nal_type == 21) *has_idr = true;
                }
                if (*has_config && *has_idr) return;
            }
            i = hdr_pos;
        } else {
            i++;
        }
    }
}

static inline uint8_t clamp_u8(int v) {
    return (uint8_t)(v < 0 ? 0 : (v > 255 ? 255 : v));
}

static void nv12_to_rgba32(
    const uint8_t* nv12,
    int stride,
    int buffer_height,
    int visible_width,
    int visible_height,
    uint8_t* dst_rgba
) {
    if (stride < visible_width) stride = visible_width;
    if (buffer_height < visible_height) buffer_height = visible_height;

    const uint8_t* y_plane = nv12;
    // UV plane starts after the full allocated buffer_height rows of Y!
    const uint8_t* uv_plane = nv12 + (stride * buffer_height);

#if defined(_M_X64) || defined(__SSE2__)
    const __m128i y_offset = _mm_set1_epi16(16);
    const __m128i uv_offset = _mm_set1_epi16(128);
    const __m128i zero = _mm_setzero_si128();
    const __m128i c_y = _mm_set1_epi16(75);
    const __m128i c_vr = _mm_set1_epi16(102);
    const __m128i c_ug = _mm_set1_epi16(-25);
    const __m128i c_vg = _mm_set1_epi16(-52);
    const __m128i c_ub = _mm_set1_epi16(129);
    const __m128i bias6 = _mm_set1_epi16(32);
    const __m128i alpha_ff = _mm_set1_epi8(-1);
#endif

    for (int y = 0; y < visible_height; y++) {
        const uint8_t* y_row = y_plane + (y * stride);
        const uint8_t* uv_row = uv_plane + ((y / 2) * stride);
        uint8_t* dst_row = dst_rgba + (y * visible_width * 4);
        int x = 0;

#if defined(_M_X64) || defined(__SSE2__)
        // Process 8 pixels per SSE2 iteration (aligned or unaligned)
        for (; x + 8 <= visible_width; x += 8) {
            // Load 8 Y bytes and widen to i16
            __m128i y_bytes = _mm_loadl_epi64((const __m128i*)(y_row + x));
            __m128i y16 = _mm_sub_epi16(_mm_unpacklo_epi8(y_bytes, zero), y_offset);
            y16 = _mm_max_epi16(y16, zero);

            // Load 4 UV pairs (8 bytes: U0,V0,U1,V1,U2,V2,U3,V3) and duplicate each for 2 pixels
            __m128i uv_bytes = _mm_loadl_epi64((const __m128i*)(uv_row + x));
            __m128i uv_u16 = _mm_unpacklo_epi8(uv_bytes, zero); // [U0,V0,U1,V1,U2,V2,U3,V3]
            __m128i u_lo = _mm_shufflelo_epi16(uv_u16, _MM_SHUFFLE(2, 2, 0, 0));
            __m128i u16 = _mm_sub_epi16(_mm_shufflehi_epi16(u_lo, _MM_SHUFFLE(2, 2, 0, 0)), uv_offset);
            __m128i v_lo = _mm_shufflelo_epi16(uv_u16, _MM_SHUFFLE(3, 3, 1, 1));
            __m128i v16 = _mm_sub_epi16(_mm_shufflehi_epi16(v_lo, _MM_SHUFFLE(3, 3, 1, 1)), uv_offset);

            // 1/4-scaled coefficients (>> 6 instead of >> 8) so every intermediate fits in signed i16 safely:
            // R = (75*Y + 102*V + 32) >> 6, G = (75*Y - 25*U - 52*V + 32) >> 6, B = (75*Y + 129*U + 32) >> 6
            __m128i y_term = _mm_mullo_epi16(y16, c_y);
            __m128i r16 = _mm_srai_epi16(_mm_add_epi16(_mm_add_epi16(y_term, _mm_mullo_epi16(v16, c_vr)), bias6), 6);
            __m128i g16 = _mm_srai_epi16(_mm_add_epi16(_mm_add_epi16(y_term, _mm_add_epi16(_mm_mullo_epi16(u16, c_ug), _mm_mullo_epi16(v16, c_vg))), bias6), 6);
            __m128i b16 = _mm_srai_epi16(_mm_add_epi16(_mm_add_epi16(y_term, _mm_mullo_epi16(u16, c_ub)), bias6), 6);

            // Pack and saturate to [0..255]
            __m128i r8 = _mm_packus_epi16(r16, zero);
            __m128i g8 = _mm_packus_epi16(g16, zero);
            __m128i b8 = _mm_packus_epi16(b16, zero);

            // Interleave R, G, B, A=255 into 8 RGBA pixels (32 bytes)
            __m128i rg = _mm_unpacklo_epi8(r8, g8);
            __m128i ba = _mm_unpacklo_epi8(b8, alpha_ff);
            __m128i rgba0 = _mm_unpacklo_epi16(rg, ba);
            __m128i rgba1 = _mm_unpackhi_epi16(rg, ba);

            _mm_storeu_si128((__m128i*)(dst_row + x * 4), rgba0);
            _mm_storeu_si128((__m128i*)(dst_row + x * 4 + 16), rgba1);
        }
#endif

        for (; x < visible_width; x++) {
            int Y = (int)y_row[x] - 16;
            int U = (int)uv_row[x & ~1] - 128;
            int V = (int)uv_row[(x & ~1) + 1] - 128;
            if (Y < 0) Y = 0;

            int c = 298 * Y;
            int r = (c + 409 * V + 128) >> 8;
            int g = (c - 100 * U - 208 * V + 128) >> 8;
            int b = (c + 516 * U + 128) >> 8;

            dst_row[x * 4 + 0] = clamp_u8(r);
            dst_row[x * 4 + 1] = clamp_u8(g);
            dst_row[x * 4 + 2] = clamp_u8(b);
            dst_row[x * 4 + 3] = 255;
        }
    }
}

static void update_output_resolution_from_type(IMFTransform* pDec, int targetW, int targetH) {
    IMFMediaType* pOutType = NULL;
    if (SUCCEEDED(pDec->GetOutputCurrentType(0, &pOutType)) && pOutType) {
        UINT32 w = 0, h = 0;
        if (SUCCEEDED(MFGetAttributeSize(pOutType, MF_MT_FRAME_SIZE, &w, &h))) {
            if (w > 0 && h > 0) {
                g_vdec.buffer_width = (int)w;
                g_vdec.buffer_height = (int)h;
            }
        }
        MFVideoArea aperture = {};
        if (SUCCEEDED(pOutType->GetBlob(MF_MT_MINIMUM_DISPLAY_APERTURE, (UINT8*)&aperture, sizeof(aperture), NULL)) &&
            aperture.Area.cx > 0 && aperture.Area.cy > 0) {
            g_vdec.width = (int)aperture.Area.cx;
            g_vdec.height = (int)aperture.Area.cy;
        } else if (targetW > 0 && targetH > 0) {
            g_vdec.width = targetW;
            g_vdec.height = targetH;
        } else {
            g_vdec.width = g_vdec.buffer_width;
            g_vdec.height = g_vdec.buffer_height;
        }
        pOutType->Release();
    }
}

static bool select_nv12_output_type(IMFTransform* pDec, int targetW, int targetH) {
    for (DWORD idx = 0; idx < 32; idx++) {
        IMFMediaType* pCandidate = NULL;
        HRESULT hr = pDec->GetOutputAvailableType(0, idx, &pCandidate);
        if (FAILED(hr) || !pCandidate) break;

        GUID subtype = GUID_NULL;
        pCandidate->GetGUID(MF_MT_SUBTYPE, &subtype);
        if (IsEqualGUID(subtype, MFVideoFormat_NV12)) {
            HRESULT hrSet = pDec->SetOutputType(0, pCandidate, 0);
            pCandidate->Release();
            if (SUCCEEDED(hrSet)) {
                update_output_resolution_from_type(pDec, targetW, targetH);
                return true;
            }
        } else {
            pCandidate->Release();
        }
    }
    return false;
}

static void close_vdec_unlocked() {
    g_vdec.active = false;
    g_vdec.has_decoded_frame = false;
    g_vdec.got_keyframe = false;
    if (g_vdec.p_decoder) {
        g_vdec.p_decoder->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
        g_vdec.p_decoder->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
        g_vdec.p_decoder->Release();
        g_vdec.p_decoder = NULL;
    }
}

#endif

KOESTREAM_EXPORT int koestream_vdec_init(int codec_id, int width, int height, int fps) {
#if defined(_WIN32)
    std::lock_guard<std::mutex> lock(g_vdec_mutex);

    int targetW = width > 0 ? width : 1280;
    int targetH = height > 0 ? height : 720;
    int targetFps = fps > 0 ? fps : 30;

    if (g_vdec.active &&
        g_vdec.p_decoder != NULL &&
        g_vdec.codec_id == codec_id &&
        g_vdec.width == targetW &&
        g_vdec.height == targetH) {
            return 0;
    }

    close_vdec_unlocked();

    HRESULT hrCo = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    (void)hrCo;

    if (!g_vdec.mf_started) {
        if (SUCCEEDED(MFStartup(MF_VERSION, MFSTARTUP_NOSOCKET))) {
            g_vdec.mf_started = true;
        }
    }

    MFT_REGISTER_TYPE_INFO inputInfo = {};
    inputInfo.guidMajorType = MFMediaType_Video;
    GUID targetSubtype = MFVideoFormat_H264;
    if (codec_id == 1) {
        targetSubtype = MFVideoFormat_HEVC;
    } else if (codec_id == 2) {
        targetSubtype = KOESTREAM_MFVideoFormat_AV1;
    }
    inputInfo.guidSubtype = targetSubtype;

    IMFActivate** ppActivate = NULL;
    UINT32 count = 0;
    // 1. Try finding a hardware-accelerated synchronous decoder
    UINT32 hwFlags = MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_LOCALMFT | MFT_ENUM_FLAG_SORTANDFILTER | MFT_ENUM_FLAG_HARDWARE;

    HRESULT hr = MFTEnumEx(
        MFT_CATEGORY_VIDEO_DECODER,
        hwFlags,
        &inputInfo,
        NULL,
        &ppActivate,
        &count
    );

    // 2. If no hardware decoder found, fallback to software / any synchronous MFT (e.g. Microsoft AV1 Video Extension or HEVC Extension)
    if (FAILED(hr) || count == 0 || !ppActivate) {
        UINT32 swFlags = MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_LOCALMFT | MFT_ENUM_FLAG_SORTANDFILTER;
        hr = MFTEnumEx(
            MFT_CATEGORY_VIDEO_DECODER,
            swFlags,
            &inputInfo,
            NULL,
            &ppActivate,
            &count
        );
    }

    if (FAILED(hr) || count == 0 || !ppActivate) {
            return -1;
    }

    IMFTransform* pDecoder = NULL;
    hr = ppActivate[0]->ActivateObject(__uuidof(IMFTransform), (void**)&pDecoder);
    for (UINT32 i = 0; i < count; i++) {
        ppActivate[i]->Release();
    }
    CoTaskMemFree(ppActivate);

    if (FAILED(hr) || !pDecoder) {
            return -2;
    }

    // Enable zero-buffering low-latency decoding mode on the MFT
    IMFAttributes* pAttr = NULL;
    if (SUCCEEDED(pDecoder->GetAttributes(&pAttr)) && pAttr) {
        pAttr->SetUINT32(CODECAPI_AVLowLatencyMode, TRUE);
        pAttr->Release();
    }

    IMFMediaType* pInType = NULL;
    if (SUCCEEDED(MFCreateMediaType(&pInType)) && pInType) {
        pInType->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
        pInType->SetGUID(MF_MT_SUBTYPE, inputInfo.guidSubtype);
        MFSetAttributeSize(pInType, MF_MT_FRAME_SIZE, (UINT32)targetW, (UINT32)targetH);
        MFSetAttributeRatio(pInType, MF_MT_FRAME_RATE, (UINT32)targetFps, 1);
        MFSetAttributeRatio(pInType, MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
        pInType->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
        pDecoder->SetInputType(0, pInType, 0);
        pInType->Release();
    }

    select_nv12_output_type(pDecoder, targetW, targetH);

    pDecoder->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
    pDecoder->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
    pDecoder->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);

    g_vdec.p_decoder = pDecoder;
    g_vdec.codec_id = codec_id;
    g_vdec.width = targetW;
    g_vdec.height = targetH;
    g_vdec.buffer_width = targetW;
    g_vdec.buffer_height = targetH;
    g_vdec.fps = targetFps;
    g_vdec.got_keyframe = false;
    g_vdec.active = true;

    return 0;
#else
    return 0;
#endif
}

KOESTREAM_EXPORT int koestream_vdec_is_codec_supported(int codec_id) {
#if defined(_WIN32)
    std::lock_guard<std::mutex> lock(g_vdec_mutex);

    HRESULT hrCo = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    (void)hrCo;

    if (!g_vdec.mf_started) {
        if (SUCCEEDED(MFStartup(MF_VERSION, MFSTARTUP_NOSOCKET))) {
            g_vdec.mf_started = true;
        }
    }

    MFT_REGISTER_TYPE_INFO inputInfo = {};
    inputInfo.guidMajorType = MFMediaType_Video;
    GUID targetSubtype = MFVideoFormat_H264;
    if (codec_id == 1) {
        targetSubtype = MFVideoFormat_HEVC;
    } else if (codec_id == 2) {
        targetSubtype = KOESTREAM_MFVideoFormat_AV1;
    }
    inputInfo.guidSubtype = targetSubtype;

    IMFActivate** ppActivate = NULL;
    UINT32 count = 0;
    UINT32 hwFlags = MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_LOCALMFT | MFT_ENUM_FLAG_SORTANDFILTER | MFT_ENUM_FLAG_HARDWARE;

    HRESULT hr = MFTEnumEx(MFT_CATEGORY_VIDEO_DECODER, hwFlags, &inputInfo, NULL, &ppActivate, &count);
    if (FAILED(hr) || count == 0 || !ppActivate) {
        UINT32 swFlags = MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_LOCALMFT | MFT_ENUM_FLAG_SORTANDFILTER;
        hr = MFTEnumEx(MFT_CATEGORY_VIDEO_DECODER, swFlags, &inputInfo, NULL, &ppActivate, &count);
    }

    int supported = (SUCCEEDED(hr) && count > 0 && ppActivate != NULL) ? 1 : 0;
    if (ppActivate) {
        for (UINT32 i = 0; i < count; i++) {
            if (ppActivate[i]) ppActivate[i]->Release();
        }
        CoTaskMemFree(ppActivate);
    }

    return supported;
#else
    return codec_id == 0 ? 1 : 0;
#endif
}

KOESTREAM_EXPORT void koestream_vdec_set_rotation(int quarter_turns) {
#if defined(_WIN32)
    std::lock_guard<std::mutex> lock(g_vdec_mutex);
    g_vdec.rotation_quarter_turns = (quarter_turns % 4 + 4) % 4;
#endif
}

KOESTREAM_EXPORT void koestream_vdec_set_mirror(int mirror_horizontal) {
#if defined(_WIN32)
    std::lock_guard<std::mutex> lock(g_vdec_mutex);
    g_vdec.mirror_horizontal = mirror_horizontal ? 1 : 0;
#endif
}

KOESTREAM_EXPORT int koestream_vdec_decode_nalu(
    const uint8_t* nalu_bytes,
    int nalu_len,
    int64_t timestamp_us,
    int push_to_vcam
) {
    if (!nalu_bytes || nalu_len <= 0) return -1;
#if defined(_WIN32)
    std::lock_guard<std::mutex> lock(g_vdec_mutex);

    if (!g_vdec.active || !g_vdec.p_decoder) {
            return -2;
    }

    // Ensure Annex-B 0x00000001 start code prefix is present for H.264 (0) and HEVC (1).
    // AV1 (2) uses raw OBUs directly, so we do not prepend start codes.
    const uint8_t* samplePtr = nalu_bytes;
    DWORD sampleLen = (DWORD)nalu_len;

    if (g_vdec.codec_id != 2) {
        bool hasStartCode = (nalu_len >= 4 &&
                             nalu_bytes[0] == 0x00 &&
                             nalu_bytes[1] == 0x00 &&
                             nalu_bytes[2] == 0x00 &&
                             nalu_bytes[3] == 0x01) ||
                            (nalu_len >= 3 &&
                             nalu_bytes[0] == 0x00 &&
                             nalu_bytes[1] == 0x00 &&
                             nalu_bytes[2] == 0x01);

        if (!hasStartCode) {
            size_t needed = (size_t)nalu_len + 4;
            if (!g_vdec.annexb_scratch || g_vdec.annexb_capacity < needed) {
                if (g_vdec.annexb_scratch) free(g_vdec.annexb_scratch);
                g_vdec.annexb_scratch = (uint8_t*)malloc(needed);
                g_vdec.annexb_capacity = g_vdec.annexb_scratch ? needed : 0;
            }
            if (g_vdec.annexb_scratch) {
                g_vdec.annexb_scratch[0] = 0x00;
                g_vdec.annexb_scratch[1] = 0x00;
                g_vdec.annexb_scratch[2] = 0x00;
                g_vdec.annexb_scratch[3] = 0x01;
                memcpy(g_vdec.annexb_scratch + 4, nalu_bytes, (size_t)nalu_len);
                samplePtr = g_vdec.annexb_scratch;
                sampleLen = (DWORD)needed;
            }
        }
    }

    if (!g_vdec.got_keyframe) {
        bool has_config = false;
        bool has_idr = false;
        inspect_annexb_nalus(g_vdec.codec_id, samplePtr, sampleLen, &has_config, &has_idr);
        if (!has_config && !has_idr) {
            return 0;
        }
        if (has_idr) {
            g_vdec.got_keyframe = true;
        }
    }

    IMFSample* pInSample = NULL;
    IMFMediaBuffer* pInBuf = NULL;
    bool input_submitted = false;
    if (SUCCEEDED(MFCreateMemoryBuffer(sampleLen, &pInBuf)) && pInBuf) {
        BYTE* pDst = NULL;
        if (SUCCEEDED(pInBuf->Lock(&pDst, NULL, NULL)) && pDst) {
            memcpy(pDst, samplePtr, sampleLen);
            pInBuf->Unlock();
            pInBuf->SetCurrentLength(sampleLen);
        }
        if (SUCCEEDED(MFCreateSample(&pInSample)) && pInSample) {
            pInSample->AddBuffer(pInBuf);
            pInSample->SetSampleTime((LONGLONG)(timestamp_us * 10)); // 100ns units
            pInSample->SetSampleDuration(g_vdec.fps > 0 ? (10000000LL / g_vdec.fps) : 333333LL);
            HRESULT hrIn = g_vdec.p_decoder->ProcessInput(0, pInSample, 0);
            input_submitted = (hrIn != MF_E_NOTACCEPTING);
        }
        pInBuf->Release();
    }

    int decodedCount = 0;

    // Drain all available decoded frames from MFT (twice if input initially returned MF_E_NOTACCEPTING)
    for (int pass = 0; pass < 2; pass++) {
    while (true) {
        MFT_OUTPUT_STREAM_INFO streamInfo = {};
        g_vdec.p_decoder->GetOutputStreamInfo(0, &streamInfo);

        bool mftProvidesSamples =
            (streamInfo.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES)) != 0;

        MFT_OUTPUT_DATA_BUFFER outData = {};
        outData.dwStreamID = 0;

        IMFSample* pAllocatedSample = NULL;
        IMFMediaBuffer* pAllocatedBuf = NULL;

        if (!mftProvidesSamples) {
            DWORD outCapacity = streamInfo.cbSize > 0
                ? streamInfo.cbSize
                : (DWORD)(g_vdec.width * g_vdec.height * 2);
            if (SUCCEEDED(MFCreateMemoryBuffer(outCapacity, &pAllocatedBuf)) && pAllocatedBuf) {
                BYTE* pInitBytes = NULL;
                if (SUCCEEDED(pAllocatedBuf->Lock(&pInitBytes, NULL, NULL)) && pInitBytes) {
                    DWORD ySize = (DWORD)(g_vdec.width * g_vdec.height);
                    if (outCapacity >= ySize) {
                        memset(pInitBytes, 16, ySize); // Y = 16 (black in YUV)
                        memset(pInitBytes + ySize, 128, outCapacity - ySize); // UV = 128 (neutral chroma)
                    } else {
                        memset(pInitBytes, 16, outCapacity);
                    }
                    pAllocatedBuf->Unlock();
                }
                if (SUCCEEDED(MFCreateSample(&pAllocatedSample)) && pAllocatedSample) {
                    pAllocatedSample->AddBuffer(pAllocatedBuf);
                    outData.pSample = pAllocatedSample;
                }
            }
        }

        DWORD dwStatus = 0;
        HRESULT hrOut = g_vdec.p_decoder->ProcessOutput(0, 1, &outData, &dwStatus);
        if (outData.pEvents) {
            outData.pEvents->Release();
            outData.pEvents = NULL;
        }

        if (hrOut == MF_E_TRANSFORM_STREAM_CHANGE) {
            select_nv12_output_type(g_vdec.p_decoder, 0, 0);
            if (pAllocatedBuf) pAllocatedBuf->Release();
            if (pAllocatedSample) pAllocatedSample->Release();
            continue;
        }

        if (FAILED(hrOut)) {
            if (pAllocatedBuf) pAllocatedBuf->Release();
            if (pAllocatedSample) pAllocatedSample->Release();
            break;
        }

        IMFSample* pResultSample = outData.pSample;
        if (pResultSample) {
            IMFMediaBuffer* pContig = NULL;
            if (SUCCEEDED(pResultSample->ConvertToContiguousBuffer(&pContig)) && pContig) {
                BYTE* pRaw = NULL;
                DWORD curLen = 0;
                if (SUCCEEDED(pContig->Lock(&pRaw, NULL, &curLen)) && pRaw) {
                    int visW = g_vdec.width;
                    int visH = g_vdec.height;
                    int bufW = g_vdec.buffer_width > 0 ? g_vdec.buffer_width : visW;
                    int bufH = g_vdec.buffer_height > 0 ? g_vdec.buffer_height : visH;

                    // If buffer is 1088 rows for 1080p, adjust bufH so UV plane offset is exact
                    if (bufW > 0 && curLen >= (DWORD)(bufW * 1088 * 3 / 2) && visH == 1080) {
                        bufH = 1088;
                    }

                    size_t minNv12 = (size_t)(bufW * bufH * 3 / 2);
                    if (curLen >= minNv12 && visW > 0 && visH > 0) {
                        size_t neededRgba = (size_t)(visW * visH * 4);
                        if (!g_vdec.rgba_buf || g_vdec.rgba_capacity < neededRgba) {
                            if (g_vdec.rgba_buf) free(g_vdec.rgba_buf);
                            g_vdec.rgba_buf = (uint8_t*)malloc(neededRgba);
                            g_vdec.rgba_capacity = g_vdec.rgba_buf ? neededRgba : 0;
                            if (g_vdec.rgba_buf) {
                                uint32_t* pPix = (uint32_t*)g_vdec.rgba_buf;
                                size_t count = neededRgba / 4;
                                for (size_t i = 0; i < count; i++) {
                                    pPix[i] = 0xFF000000;
                                }
                            }
                        }
                        if (g_vdec.rgba_buf) {
                            nv12_to_rgba32(pRaw, bufW, bufH, visW, visH, g_vdec.rgba_buf);
                            g_vdec.has_decoded_frame = true;
                            decodedCount++;

                            // Apply rotation and/or horizontal mirror
                            const uint8_t* final_rgba = g_vdec.rgba_buf;
                            int final_w = visW;
                            int final_h = visH;

                            if (g_vdec.rotation_quarter_turns != 0 || g_vdec.mirror_horizontal != 0) {
                                if (!g_vdec.rotated_rgba_buf || g_vdec.rotated_rgba_capacity < neededRgba) {
                                    if (g_vdec.rotated_rgba_buf) free(g_vdec.rotated_rgba_buf);
                                    g_vdec.rotated_rgba_buf = (uint8_t*)malloc(neededRgba);
                                    g_vdec.rotated_rgba_capacity = g_vdec.rotated_rgba_buf ? neededRgba : 0;
                                }
                                if (g_vdec.rotated_rgba_buf) {
                                    const uint32_t* src32 = (const uint32_t*)g_vdec.rgba_buf;
                                    uint32_t* dst32 = (uint32_t*)g_vdec.rotated_rgba_buf;

                                    if (g_vdec.rotation_quarter_turns == 0) {
                                        final_w = visW;
                                        final_h = visH;
                                        for (int y = 0; y < visH; y++) {
                                            const uint32_t* row_src = src32 + y * visW;
                                            uint32_t* row_dst = dst32 + y * visW;
                                            for (int x = 0; x < visW; x++) {
                                                row_dst[x] = row_src[visW - 1 - x];
                                            }
                                        }
                                    } else {
                                        if (g_vdec.rotation_quarter_turns == 1) { // 90° Clockwise
                                            final_w = visH;
                                            final_h = visW;
                                            for (int y = 0; y < visH; y++) {
                                                const uint32_t* row_src = src32 + y * visW;
                                                int dst_x = visH - 1 - y;
                                                for (int x = 0; x < visW; x++) {
                                                    dst32[x * final_w + dst_x] = row_src[x];
                                                }
                                            }
                                        } else if (g_vdec.rotation_quarter_turns == 2) { // 180°
                                            final_w = visW;
                                            final_h = visH;
                                            int total = visW * visH;
                                            for (int i = 0; i < total; i++) {
                                                dst32[i] = src32[total - 1 - i];
                                            }
                                        } else if (g_vdec.rotation_quarter_turns == 3) { // 270° Clockwise
                                            final_w = visH;
                                            final_h = visW;
                                            for (int y = 0; y < visH; y++) {
                                                const uint32_t* row_src = src32 + y * visW;
                                                int dst_x = y;
                                                for (int x = 0; x < visW; x++) {
                                                    dst32[(visW - 1 - x) * final_w + dst_x] = row_src[x];
                                                }
                                            }
                                        }
                                        if (g_vdec.mirror_horizontal != 0) {
                                            for (int y = 0; y < final_h; y++) {
                                                uint32_t* row = dst32 + y * final_w;
                                                for (int x = 0; x < final_w / 2; x++) {
                                                    uint32_t tmp = row[x];
                                                    row[x] = row[final_w - 1 - x];
                                                    row[final_w - 1 - x] = tmp;
                                                }
                                            }
                                        }
                                    }
                                    final_rgba = g_vdec.rotated_rgba_buf;
                                }
                            }

                            // Direct C++ to C++ injection into UnityCapture / OBS Virtual Camera!
                            if (push_to_vcam) {
                                koestream_vcam_push_frame_channels(final_rgba, final_w, final_h, 4);
                            }
                        }
                    }
                    pContig->Unlock();
                }
                pContig->Release();
            }
            if (mftProvidesSamples) {
                pResultSample->Release();
            }
        }

        if (pAllocatedBuf) pAllocatedBuf->Release();
        if (pAllocatedSample) pAllocatedSample->Release();
    }

    if (!input_submitted && pInSample != NULL && pass == 0) {
        g_vdec.p_decoder->ProcessInput(0, pInSample, 0);
        input_submitted = true;
        continue;
    }
    break;
    }

    if (pInSample) {
        pInSample->Release();
    }

    return decodedCount;
#else
    return 0;
#endif
}

KOESTREAM_EXPORT uint8_t* koestream_vdec_get_input_buffer(int byte_size) {
#if defined(_WIN32)
    if (byte_size <= 0) return NULL;
    std::lock_guard<std::mutex> lock(g_vdec_mutex);
    if (g_vdec.input_nalu_buf == NULL || g_vdec.input_nalu_capacity < (size_t)byte_size) {
        if (g_vdec.input_nalu_buf != NULL) {
            free(g_vdec.input_nalu_buf);
        }
        g_vdec.input_nalu_buf = (uint8_t*)malloc((size_t)byte_size);
        g_vdec.input_nalu_capacity = g_vdec.input_nalu_buf != NULL ? (size_t)byte_size : 0;
    }
    uint8_t* ptr = g_vdec.input_nalu_buf;
    return ptr;
#else
    return NULL;
#endif
}

KOESTREAM_EXPORT const uint8_t* koestream_vdec_get_rgba_frame_ptr() {
    return koestream_vdec_get_rgba_frame(NULL, NULL);
}

KOESTREAM_EXPORT int koestream_vdec_get_width() {
#if defined(_WIN32)
    std::lock_guard<std::mutex> lock(g_vdec_mutex);
    int w = (g_vdec.rotation_quarter_turns == 1 || g_vdec.rotation_quarter_turns == 3)
        ? g_vdec.height : g_vdec.width;
    return w;
#else
    return 1280;
#endif
}

KOESTREAM_EXPORT int koestream_vdec_get_height() {
#if defined(_WIN32)
    std::lock_guard<std::mutex> lock(g_vdec_mutex);
    int h = (g_vdec.rotation_quarter_turns == 1 || g_vdec.rotation_quarter_turns == 3)
        ? g_vdec.width : g_vdec.height;
    return h;
#else
    return 720;
#endif
}

KOESTREAM_EXPORT const uint8_t* koestream_vdec_get_rgba_frame(int* out_width, int* out_height) {
#if defined(_WIN32)
    if (!g_vdec.has_decoded_frame || !g_vdec.rgba_buf) {
        return NULL;
    }
    std::lock_guard<std::mutex> lock(g_vdec_mutex);

    const uint8_t* ret = g_vdec.rgba_buf;
    int w = g_vdec.width;
    int h = g_vdec.height;

    if ((g_vdec.rotation_quarter_turns != 0 || g_vdec.mirror_horizontal != 0) && g_vdec.rotated_rgba_buf) {
        ret = g_vdec.rotated_rgba_buf;
        if (g_vdec.rotation_quarter_turns == 1 || g_vdec.rotation_quarter_turns == 3) {
            w = g_vdec.height;
            h = g_vdec.width;
        }
    }

    if (out_width) *out_width = w;
    if (out_height) *out_height = h;

    return ret;
#else
    return NULL;
#endif
}

KOESTREAM_EXPORT void koestream_vdec_close() {
#if defined(_WIN32)
    std::lock_guard<std::mutex> lock(g_vdec_mutex);
    close_vdec_unlocked();
    if (g_vdec.rgba_buf) {
        free(g_vdec.rgba_buf);
        g_vdec.rgba_buf = NULL;
        g_vdec.rgba_capacity = 0;
    }
    if (g_vdec.rotated_rgba_buf) {
        free(g_vdec.rotated_rgba_buf);
        g_vdec.rotated_rgba_buf = NULL;
        g_vdec.rotated_rgba_capacity = 0;
    }
    if (g_vdec.annexb_scratch) {
        free(g_vdec.annexb_scratch);
        g_vdec.annexb_scratch = NULL;
        g_vdec.annexb_capacity = 0;
    }
    if (g_vdec.input_nalu_buf) {
        free(g_vdec.input_nalu_buf);
        g_vdec.input_nalu_buf = NULL;
        g_vdec.input_nalu_capacity = 0;
    }
#endif
}
