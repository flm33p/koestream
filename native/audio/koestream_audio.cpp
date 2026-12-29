// KoeStream Native WASAPI Audio Output Router & PCM Injector
// Replaces flutter_webrtc's enumerateDevices() and Helper.selectAudioOutput()
// with direct Windows Core Audio (WASAPI) C-FFI bindings.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <math.h>
#include <mutex>

#if defined(_WIN32)
#define KOESTREAM_EXPORT extern "C" __declspec(dllexport)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <mmreg.h>
#include <functiondiscoverykeys_devpkey.h>
#pragma comment(lib, "ole32.lib")

// KSDATAFORMAT_SUBTYPE_IEEE_FLOAT = {00000003-0000-0010-8000-00aa00389b71}
static const GUID kSubTypeIeeeFloat = {
    0x00000003, 0x0000, 0x0010, { 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71 }
};
#else
#define KOESTREAM_EXPORT extern "C" __attribute__((visibility("default")))
#endif

KOESTREAM_EXPORT int koestream_audio_list_outputs(char* out_json, int max_len);
KOESTREAM_EXPORT int koestream_audio_open_output(const char* device_id, int sample_rate, int channels);
KOESTREAM_EXPORT double koestream_audio_push_pcm(const int16_t* pcm_samples, int sample_count, double volume_gain);
KOESTREAM_EXPORT void koestream_audio_close_output();

#if defined(_WIN32)

struct WasapiAudioContext {
    bool com_initialized;
    IMMDevice* p_device;
    IAudioClient* p_audio_client;
    IAudioRenderClient* p_render_client;
    UINT32 buffer_frame_count;
    int active_sample_rate;
    int input_channels;
    int mix_channels;
    bool mix_is_float;
    int mix_bits_per_sample;
    bool active;
    char current_device_id[256];
};

static std::mutex g_audio_mutex;
static WasapiAudioContext g_audio = {
    false, NULL, NULL, NULL, 0, 48000, 1, 1, false, 16, false, { 0 }
};

static void wide_to_utf8(const WCHAR* wstr, char* out, int max_out) {
    if (!wstr || max_out <= 0) {
        if (max_out > 0) out[0] = '\0';
        return;
    }
    int n = WideCharToMultiByte(CP_UTF8, 0, wstr, -1, out, max_out, NULL, NULL);
    if (n <= 0) out[0] = '\0';
}

static void json_escape(const char* src, char* dst, int max_dst) {
    int j = 0;
    for (int i = 0; src[i] != '\0' && j < max_dst - 2; i++) {
        char c = src[i];
        if (c == '"' || c == '\\') {
            if (j + 2 >= max_dst - 1) break;
            dst[j++] = '\\';
            dst[j++] = c;
        } else if ((unsigned char)c >= 0x20) {
            dst[j++] = c;
        }
    }
    dst[j] = '\0';
}

static bool contains_icase(const char* haystack, const char* needle) {
    if (!haystack || !needle || !needle[0]) return false;
    size_t hlen = strlen(haystack);
    size_t nlen = strlen(needle);
    if (nlen > hlen) return false;
    for (size_t i = 0; i + nlen <= hlen; i++) {
        bool match = true;
        for (size_t k = 0; k < nlen; k++) {
            char c1 = haystack[i + k];
            char c2 = needle[k];
            if (c1 >= 'A' && c1 <= 'Z') c1 += 32;
            if (c2 >= 'A' && c2 <= 'Z') c2 += 32;
            if (c1 != c2) {
                match = false;
                break;
            }
        }
        if (match) return true;
    }
    return false;
}

static bool is_virtual_audio_name(const char* name) {
    static const char* const kVirtualPatterns[] = {
        "cable",
        "vb-audio",
        "voicemeeter",
        "virtual",
        "steam",
        "sonar",
        "wave link",
        "voicemod",
        "line 1",
        "16ch",
    };
    for (size_t i = 0; i < sizeof(kVirtualPatterns) / sizeof(kVirtualPatterns[0]); i++) {
        if (contains_icase(name, kVirtualPatterns[i])) {
            return true;
        }
    }
    return false;
}

static void read_device_friendly_name(IMMDevice* pDev, char* nameUtf8, int maxLen) {
    if (!nameUtf8 || maxLen <= 0) return;
    nameUtf8[0] = '\0';
    if (!pDev) return;
    IPropertyStore* pProps = NULL;
    if (SUCCEEDED(pDev->OpenPropertyStore(STGM_READ, &pProps)) && pProps) {
        PROPVARIANT varName;
        PropVariantInit(&varName);
        if (SUCCEEDED(pProps->GetValue(PKEY_Device_FriendlyName, &varName)) &&
            varName.vt == VT_LPWSTR && varName.pwszVal) {
            wide_to_utf8(varName.pwszVal, nameUtf8, maxLen);
        }
        PropVariantClear(&varName);
        pProps->Release();
    }
}

static void close_output_unlocked() {
    g_audio.active = false;
    if (g_audio.p_audio_client) {
        g_audio.p_audio_client->Stop();
    }
    if (g_audio.p_render_client) {
        g_audio.p_render_client->Release();
        g_audio.p_render_client = NULL;
    }
    if (g_audio.p_audio_client) {
        g_audio.p_audio_client->Release();
        g_audio.p_audio_client = NULL;
    }
    if (g_audio.p_device) {
        g_audio.p_device->Release();
        g_audio.p_device = NULL;
    }
    g_audio.buffer_frame_count = 0;
    g_audio.active_sample_rate = 48000;
    g_audio.input_channels = 1;
    g_audio.mix_channels = 1;
    g_audio.mix_is_float = false;
    g_audio.mix_bits_per_sample = 16;
    g_audio.current_device_id[0] = '\0';
    if (g_audio.com_initialized) {
        CoUninitialize();
        g_audio.com_initialized = false;
    }
}

#endif

KOESTREAM_EXPORT int koestream_audio_list_outputs(char* out_json, int max_len) {
    if (!out_json || max_len < 4) return -1;
#if defined(_WIN32)
    HRESULT hrCo = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    bool needUninit = SUCCEEDED(hrCo);

    IMMDeviceEnumerator* pEnum = NULL;
    HRESULT hr = CoCreateInstance(
        __uuidof(MMDeviceEnumerator),
        NULL,
        CLSCTX_ALL,
        __uuidof(IMMDeviceEnumerator),
        (void**)&pEnum
    );
    if (FAILED(hr) || !pEnum) {
        snprintf(out_json, (size_t)max_len, "[]");
        if (needUninit) CoUninitialize();
        return 2;
    }

    IMMDeviceCollection* pCollection = NULL;
    hr = pEnum->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &pCollection);
    if (FAILED(hr) || !pCollection) {
        pEnum->Release();
        snprintf(out_json, (size_t)max_len, "[]");
        if (needUninit) CoUninitialize();
        return 2;
    }

    UINT count = 0;
    pCollection->GetCount(&count);

    int pos = 0;
    pos += snprintf(out_json + pos, (size_t)(max_len - pos), "[");
    bool first = true;

    for (UINT i = 0; i < count; i++) {
        IMMDevice* pDev = NULL;
        if (FAILED(pCollection->Item(i, &pDev)) || !pDev) continue;

        LPWSTR wstrId = NULL;
        char idUtf8[256] = { 0 };
        char idEsc[512] = { 0 };
        if (SUCCEEDED(pDev->GetId(&wstrId)) && wstrId) {
            wide_to_utf8(wstrId, idUtf8, sizeof(idUtf8));
            json_escape(idUtf8, idEsc, sizeof(idEsc));
            CoTaskMemFree(wstrId);
        }

        char nameUtf8[256] = { 0 };
        char nameEsc[512] = { 0 };
        IPropertyStore* pProps = NULL;
        if (SUCCEEDED(pDev->OpenPropertyStore(STGM_READ, &pProps)) && pProps) {
            PROPVARIANT varName;
            PropVariantInit(&varName);
            if (SUCCEEDED(pProps->GetValue(PKEY_Device_FriendlyName, &varName))) {
                if (varName.vt == VT_LPWSTR && varName.pwszVal) {
                    wide_to_utf8(varName.pwszVal, nameUtf8, sizeof(nameUtf8));
                    json_escape(nameUtf8, nameEsc, sizeof(nameEsc));
                }
            }
            PropVariantClear(&varName);
            pProps->Release();
        }

        pDev->Release();

        if (contains_icase(nameUtf8, "16ch")) {
            continue;
        }

        if (idEsc[0] != '\0' && pos + 64 < max_len) {
            int written = snprintf(
                out_json + pos,
                (size_t)(max_len - pos),
                "%s{\"id\":\"%s\",\"name\":\"%s\"}",
                first ? "" : ",",
                idEsc,
                nameEsc[0] != '\0' ? nameEsc : idEsc
            );
            if (written > 0 && pos + written < max_len - 2) {
                pos += written;
                first = false;
            }
        }
    }

    pos += snprintf(out_json + pos, (size_t)(max_len - pos), "]");
    pCollection->Release();
    pEnum->Release();
    if (needUninit) CoUninitialize();
    return pos;
#else
    snprintf(out_json, (size_t)max_len, "[]");
    return 2;
#endif
}

KOESTREAM_EXPORT int koestream_audio_open_output(const char* device_id, int sample_rate, int channels) {
#if defined(_WIN32)
    std::lock_guard<std::mutex> lock(g_audio_mutex);

    int targetRate = sample_rate > 0 ? sample_rate : 48000;
    int targetChannels = (channels == 2) ? 2 : 1;
    const char* reqId = (device_id && device_id[0] != '\0') ? device_id : "default";

    if (g_audio.active &&
        strcmp(g_audio.current_device_id, reqId) == 0 &&
        g_audio.active_sample_rate == targetRate &&
        g_audio.input_channels == targetChannels) {
        return 0;
    }

    close_output_unlocked();

    HRESULT hrCo = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    g_audio.com_initialized = SUCCEEDED(hrCo);

    IMMDeviceEnumerator* pEnum = NULL;
    HRESULT hr = CoCreateInstance(
        __uuidof(MMDeviceEnumerator),
        NULL,
        CLSCTX_ALL,
        __uuidof(IMMDeviceEnumerator),
        (void**)&pEnum
    );
    if (FAILED(hr) || !pEnum) {
        if (g_audio.com_initialized) { CoUninitialize(); g_audio.com_initialized = false; }
        return -1;
    }

    IMMDevice* pSelected = NULL;

    // Resolve device by exact ID, friendly-name match (e.g. "cable input" / "wasapi_vbcable_input"),
    // "virtual_auto" (first active virtual cable), "default_physical" (default Windows speakers/headphones,
    // skipping virtual cables), or "default".
    const bool allowDefaultFallback =
        (strcmp(reqId, "default") == 0 || strcmp(reqId, "default_physical") == 0);

    if (strcmp(reqId, "default_physical") == 0) {
        IMMDevice* pDefault = NULL;
        if (SUCCEEDED(pEnum->GetDefaultAudioEndpoint(eRender, eConsole, &pDefault)) && pDefault) {
            char defName[256] = { 0 };
            read_device_friendly_name(pDefault, defName, sizeof(defName));
            if (!is_virtual_audio_name(defName)) {
                pSelected = pDefault;
            } else {
                pDefault->Release();
            }
        }
        if (!pSelected) {
            IMMDeviceCollection* pCol = NULL;
            if (SUCCEEDED(pEnum->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &pCol)) && pCol) {
                UINT count = 0;
                pCol->GetCount(&count);
                for (UINT i = 0; i < count; i++) {
                    IMMDevice* pDev = NULL;
                    if (FAILED(pCol->Item(i, &pDev)) || !pDev) continue;
                    char nameUtf8[256] = { 0 };
                    read_device_friendly_name(pDev, nameUtf8, sizeof(nameUtf8));
                    if (!is_virtual_audio_name(nameUtf8)) {
                        pSelected = pDev;
                        break;
                    }
                    pDev->Release();
                }
                pCol->Release();
            }
        }
    } else if (strcmp(reqId, "default") != 0) {
        const bool matchAnyVirtual = (strcmp(reqId, "virtual_auto") == 0);
        const char* searchPattern = reqId;
        if (strcmp(reqId, "wasapi_vbcable_input") == 0) {
            searchPattern = "cable input";
        } else if (strcmp(reqId, "wasapi_steam_mic") == 0) {
            searchPattern = "steam";
        }

        IMMDeviceCollection* pCol = NULL;
        if (SUCCEEDED(pEnum->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &pCol)) && pCol) {
            UINT count = 0;
            pCol->GetCount(&count);
            for (UINT i = 0; i < count; i++) {
                IMMDevice* pDev = NULL;
                if (FAILED(pCol->Item(i, &pDev)) || !pDev) continue;

                LPWSTR wstrId = NULL;
                char idUtf8[256] = { 0 };
                if (SUCCEEDED(pDev->GetId(&wstrId)) && wstrId) {
                    wide_to_utf8(wstrId, idUtf8, sizeof(idUtf8));
                    CoTaskMemFree(wstrId);
                }

                char nameUtf8[256] = { 0 };
                read_device_friendly_name(pDev, nameUtf8, sizeof(nameUtf8));

                bool is16Ch = contains_icase(nameUtf8, "16ch");
                bool matches = matchAnyVirtual
                    ? is_virtual_audio_name(nameUtf8)
                    : (strcmp(idUtf8, reqId) == 0 || contains_icase(nameUtf8, searchPattern));
                if (!is16Ch && matches) {
                    pSelected = pDev;
                    break;
                }
                pDev->Release();
            }
            pCol->Release();
        }
    }

    if (!pSelected && allowDefaultFallback) {
        pEnum->GetDefaultAudioEndpoint(eRender, eConsole, &pSelected);
    }
    pEnum->Release();

    if (!pSelected) {
        if (g_audio.com_initialized) { CoUninitialize(); g_audio.com_initialized = false; }
        return allowDefaultFallback ? -2 : -6;
    }

    IAudioClient* pClient = NULL;
    hr = pSelected->Activate(__uuidof(IAudioClient), CLSCTX_ALL, NULL, (void**)&pClient);
    if (FAILED(hr) || !pClient) {
        pSelected->Release();
        if (g_audio.com_initialized) { CoUninitialize(); g_audio.com_initialized = false; }
        return -3;
    }

    WAVEFORMATEX wfx = {};
    wfx.wFormatTag = WAVE_FORMAT_PCM;
    wfx.nChannels = (WORD)targetChannels;
    wfx.nSamplesPerSec = (DWORD)targetRate;
    wfx.wBitsPerSample = 16;
    wfx.nBlockAlign = (WORD)((wfx.nChannels * wfx.wBitsPerSample) / 8);
    wfx.nAvgBytesPerSec = wfx.nSamplesPerSec * wfx.nBlockAlign;
    wfx.cbSize = 0;

    // 60 ms low-latency ring buffer with automatic WASAPI sample-rate & channel conversion.
    // Fallback chain: requested mono/stereo 16-bit -> stereo 16-bit -> device native mix format.
    REFERENCE_TIME hnsRequestedDuration = 600000;
    DWORD streamFlags = AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
    int negotiatedMixChannels = targetChannels;
    bool negotiatedIsFloat = false;
    int negotiatedBits = 16;

    hr = pClient->Initialize(
        AUDCLNT_SHAREMODE_SHARED,
        streamFlags,
        hnsRequestedDuration,
        0,
        &wfx,
        NULL
    );

    if (FAILED(hr) && targetChannels == 1) {
        WAVEFORMATEX wfxStereo = wfx;
        wfxStereo.nChannels = 2;
        wfxStereo.nBlockAlign = (WORD)((wfxStereo.nChannels * wfxStereo.wBitsPerSample) / 8);
        wfxStereo.nAvgBytesPerSec = wfxStereo.nSamplesPerSec * wfxStereo.nBlockAlign;
        hr = pClient->Initialize(
            AUDCLNT_SHAREMODE_SHARED,
            streamFlags,
            hnsRequestedDuration,
            0,
            &wfxStereo,
            NULL
        );
        if (SUCCEEDED(hr)) {
            negotiatedMixChannels = 2;
        }
    }

    if (FAILED(hr)) {
        WAVEFORMATEX* pMixFmt = NULL;
        if (SUCCEEDED(pClient->GetMixFormat(&pMixFmt)) && pMixFmt) {
            hr = pClient->Initialize(
                AUDCLNT_SHAREMODE_SHARED,
                0,
                hnsRequestedDuration,
                0,
                pMixFmt,
                NULL
            );
            if (SUCCEEDED(hr)) {
                negotiatedMixChannels = (int)pMixFmt->nChannels;
                negotiatedBits = (int)pMixFmt->wBitsPerSample;
                if (pMixFmt->wFormatTag == WAVE_FORMAT_IEEE_FLOAT) {
                    negotiatedIsFloat = true;
                } else if (pMixFmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
                           pMixFmt->cbSize >= 22) {
                    WAVEFORMATEXTENSIBLE* pExt = (WAVEFORMATEXTENSIBLE*)pMixFmt;
                    negotiatedIsFloat = (memcmp(&pExt->SubFormat, &kSubTypeIeeeFloat, sizeof(GUID)) == 0);
                }
            }
            CoTaskMemFree(pMixFmt);
        }
    }

    if (FAILED(hr)) {
        pClient->Release();
        pSelected->Release();
        if (g_audio.com_initialized) { CoUninitialize(); g_audio.com_initialized = false; }
        return -4;
    }

    UINT32 bufferFrameCount = 0;
    pClient->GetBufferSize(&bufferFrameCount);

    IAudioRenderClient* pRender = NULL;
    hr = pClient->GetService(__uuidof(IAudioRenderClient), (void**)&pRender);
    if (FAILED(hr) || !pRender) {
        pClient->Release();
        pSelected->Release();
        if (g_audio.com_initialized) { CoUninitialize(); g_audio.com_initialized = false; }
        return -5;
    }

    pClient->Start();

    g_audio.p_device = pSelected;
    g_audio.p_audio_client = pClient;
    g_audio.p_render_client = pRender;
    g_audio.buffer_frame_count = bufferFrameCount;
    g_audio.active_sample_rate = targetRate;
    g_audio.input_channels = targetChannels;
    g_audio.mix_channels = negotiatedMixChannels > 0 ? negotiatedMixChannels : 1;
    g_audio.mix_is_float = negotiatedIsFloat;
    g_audio.mix_bits_per_sample = negotiatedBits;
    g_audio.active = true;
    strncpy_s(g_audio.current_device_id, sizeof(g_audio.current_device_id), reqId, _TRUNCATE);

    return 0;
#else
    return 0;
#endif
}

KOESTREAM_EXPORT double koestream_audio_push_pcm(
    const int16_t* pcm_samples,
    int sample_count,
    double volume_gain
) {
    if (!pcm_samples || sample_count <= 0) return 0.0;

    // Compute RMS VU meter level (0.0 .. 1.0)
    double sumSq = 0.0;
    for (int i = 0; i < sample_count; i++) {
        double norm = (double)pcm_samples[i] / 32768.0;
        sumSq += norm * norm;
    }
    double rms = sqrt(sumSq / (double)sample_count);
    double vuLevel = rms * 3.2;
    if (vuLevel > 1.0) vuLevel = 1.0;

#if defined(_WIN32)
    std::lock_guard<std::mutex> lock(g_audio_mutex);

    if (g_audio.active &&
        g_audio.p_audio_client &&
        g_audio.p_render_client &&
        volume_gain > 0.001) {
        int inCh = g_audio.input_channels > 0 ? g_audio.input_channels : 1;
        int outCh = g_audio.mix_channels > 0 ? g_audio.mix_channels : 1;
        UINT32 incomingFrames = (UINT32)(sample_count / inCh);
        UINT32 numFramesPadding = 0;
        if (SUCCEEDED(g_audio.p_audio_client->GetCurrentPadding(&numFramesPadding))) {
            UINT32 availableFrames = (g_audio.buffer_frame_count > numFramesPadding)
                ? (g_audio.buffer_frame_count - numFramesPadding)
                : 0;
            UINT32 framesToWrite = incomingFrames < availableFrames ? incomingFrames : availableFrames;
            if (framesToWrite > 0) {
                BYTE* pData = NULL;
                if (SUCCEEDED(g_audio.p_render_client->GetBuffer(framesToWrite, &pData)) && pData) {
                    if (g_audio.mix_is_float) {
                        float* dst = (float*)pData;
                        for (UINT32 f = 0; f < framesToWrite; f++) {
                            for (int c = 0; c < outCh; c++) {
                                float val = 0.0f;
                                if (c < inCh) {
                                    val = ((float)pcm_samples[f * inCh + c] / 32768.0f) * (float)volume_gain;
                                } else if (inCh == 1 && c == 1) {
                                    val = ((float)pcm_samples[f] / 32768.0f) * (float)volume_gain;
                                }
                                if (val > 1.0f) val = 1.0f;
                                if (val < -1.0f) val = -1.0f;
                                dst[f * outCh + c] = val;
                            }
                        }
                    } else if (g_audio.mix_bits_per_sample == 32) {
                        int32_t* dst = (int32_t*)pData;
                        for (UINT32 f = 0; f < framesToWrite; f++) {
                            for (int c = 0; c < outCh; c++) {
                                double scaled = 0.0;
                                if (c < inCh) {
                                    scaled = (double)pcm_samples[f * inCh + c] * volume_gain;
                                } else if (inCh == 1 && c == 1) {
                                    scaled = (double)pcm_samples[f] * volume_gain;
                                }
                                if (scaled > 32767.0) scaled = 32767.0;
                                if (scaled < -32768.0) scaled = -32768.0;
                                dst[f * outCh + c] = ((int32_t)scaled) << 16;
                            }
                        }
                    } else {
                        int16_t* dst = (int16_t*)pData;
                        for (UINT32 f = 0; f < framesToWrite; f++) {
                            for (int c = 0; c < outCh; c++) {
                                double scaled = 0.0;
                                if (c < inCh) {
                                    scaled = (double)pcm_samples[f * inCh + c] * volume_gain;
                                } else if (inCh == 1 && c == 1) {
                                    scaled = (double)pcm_samples[f] * volume_gain;
                                }
                                if (scaled > 32767.0) scaled = 32767.0;
                                if (scaled < -32768.0) scaled = -32768.0;
                                dst[f * outCh + c] = (int16_t)scaled;
                            }
                        }
                    }
                    g_audio.p_render_client->ReleaseBuffer(framesToWrite, 0);
                }
            }
        }
    }

#endif
    return vuLevel;
}

KOESTREAM_EXPORT void koestream_audio_close_output() {
#if defined(_WIN32)
    std::lock_guard<std::mutex> lock(g_audio_mutex);
    close_output_unlocked();
#endif
}
