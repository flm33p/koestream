// KoeStream Virtual Camera DirectShow Capture Source Filter (MIT License).
// Clean-room pure Windows SDK COM implementation (zero DirectShow BaseClasses dependency).
// Registers under HKEY_CURRENT_USER (no administrator privileges required).

#include <windows.h>
#include <ole2.h>
#include <dshow.h>
#include <strmif.h>
#include <amvideo.h>
#include <dvdmedia.h>
#include <timeapi.h>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <thread>
#include <vector>

#include "shared_mem.h"

#pragma comment(lib, "strmiids.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "oleaut32.lib")
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "winmm.lib")

// {5C2CD55C-92AD-4999-8666-912BD3E70010}
static const CLSID CLSID_KoeStreamVcam =
    { 0x5c2cd55c, 0x92ad, 0x4999, { 0x86, 0x66, 0x91, 0x2b, 0xd3, 0xe7, 0x00, 0x10 } };
static const WCHAR* kFilterName = L"KoeStream Virtual Camera";
static const WCHAR* kPinName = L"Capture";
static const WCHAR* kClsidStr = L"{5C2CD55C-92AD-4999-8666-912BD3E70010}";

static HMODULE g_hModule = nullptr;
static std::atomic<long> g_dllRefCount{ 0 };

struct VideoFormatPreset {
    int width;
    int height;
    int fps;
    WORD bits;
};

static const VideoFormatPreset kPresets[] = {
    { 1920, 1080, 30, 32 },
    { 1920, 1080, 60, 32 },
    { 1280, 720, 30, 32 },
    { 1280, 720, 60, 32 },
    { 960, 540, 30, 32 },
    { 1920, 1080, 30, 24 },
    { 1280, 720, 30, 24 },
};
static constexpr int kPresetCount = static_cast<int>(sizeof(kPresets) / sizeof(kPresets[0]));

static HRESULT fill_media_type(AM_MEDIA_TYPE* pmt, const VideoFormatPreset& p) {
    if (!pmt) return E_POINTER;
    ZeroMemory(pmt, sizeof(AM_MEDIA_TYPE));
    auto* vih = static_cast<VIDEOINFOHEADER*>(CoTaskMemAlloc(sizeof(VIDEOINFOHEADER)));
    if (!vih) return E_OUTOFMEMORY;
    ZeroMemory(vih, sizeof(VIDEOINFOHEADER));

    const DWORD stride = static_cast<DWORD>(p.width) * (p.bits / 8);
    const DWORD img_size = stride * static_cast<DWORD>(p.height);

    vih->AvgTimePerFrame = 10000000LL / p.fps;
    vih->dwBitRate = img_size * 8 * p.fps;
    vih->bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    vih->bmiHeader.biWidth = p.width;
    vih->bmiHeader.biHeight = p.height; // positive = bottom-up DIB
    vih->bmiHeader.biPlanes = 1;
    vih->bmiHeader.biBitCount = p.bits;
    vih->bmiHeader.biCompression = BI_RGB;
    vih->bmiHeader.biSizeImage = img_size;

    pmt->majortype = MEDIATYPE_Video;
    pmt->subtype = (p.bits == 32) ? MEDIASUBTYPE_RGB32 : MEDIASUBTYPE_RGB24;
    pmt->bFixedSizeSamples = TRUE;
    pmt->bTemporalCompression = FALSE;
    pmt->lSampleSize = img_size;
    pmt->formattype = FORMAT_VideoInfo;
    pmt->cbFormat = sizeof(VIDEOINFOHEADER);
    pmt->pbFormat = reinterpret_cast<BYTE*>(vih);
    return S_OK;
}

static HRESULT copy_media_type(AM_MEDIA_TYPE* dst, const AM_MEDIA_TYPE* src) {
    if (!dst || !src) return E_POINTER;
    *dst = *src;
    dst->pUnk = nullptr;
    dst->pbFormat = nullptr;
    if (src->cbFormat > 0 && src->pbFormat) {
        dst->pbFormat = static_cast<BYTE*>(CoTaskMemAlloc(src->cbFormat));
        if (!dst->pbFormat) return E_OUTOFMEMORY;
        memcpy(dst->pbFormat, src->pbFormat, src->cbFormat);
    }
    if (src->pUnk) {
        dst->pUnk = src->pUnk;
        dst->pUnk->AddRef();
    }
    return S_OK;
}

static void free_media_type_fields(AM_MEDIA_TYPE& mt) {
    if (mt.cbFormat && mt.pbFormat) {
        CoTaskMemFree(mt.pbFormat);
        mt.pbFormat = nullptr;
        mt.cbFormat = 0;
    }
    if (mt.pUnk) {
        mt.pUnk->Release();
        mt.pUnk = nullptr;
    }
}

static void delete_media_type(AM_MEDIA_TYPE* pmt) {
    if (!pmt) return;
    free_media_type_fields(*pmt);
    CoTaskMemFree(pmt);
}

static void fill_standby_frame(uint8_t* dst, int w, int h, int bits) {
    const int bpp = bits / 8;
    for (int y = 0; y < h; ++y) {
        const bool border = (y < 6 || y >= h - 6);
        uint8_t* row = dst + static_cast<size_t>(y) * static_cast<size_t>(w) * bpp;
        for (int x = 0; x < w; ++x) {
            uint8_t* p = row + x * bpp;
            if (border) {
                p[0] = 255; p[1] = 210; p[2] = 0; // Cyan bar #00D2FF in BGR
            } else {
                p[0] = 28; p[1] = 20; p[2] = 18; // Dark midnight #12141C in BGR
            }
            if (bpp == 4) p[3] = 255;
        }
    }
}

class KoeStreamVcamFilter;

class KoeStreamEnumMediaTypes final : public IEnumMediaTypes {
public:
    explicit KoeStreamEnumMediaTypes(int start = 0) : m_index(start) { g_dllRefCount++; }
    ~KoeStreamEnumMediaTypes() { g_dllRefCount--; }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_IEnumMediaTypes) {
            *ppv = static_cast<IEnumMediaTypes*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++m_ref; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG r = --m_ref;
        if (r == 0) delete this;
        return r;
    }

    HRESULT STDMETHODCALLTYPE Next(ULONG cMediaTypes, AM_MEDIA_TYPE** ppMediaTypes, ULONG* pcFetched) override {
        if (!ppMediaTypes) return E_POINTER;
        ULONG fetched = 0;
        while (fetched < cMediaTypes && m_index < kPresetCount) {
            auto* pmt = static_cast<AM_MEDIA_TYPE*>(CoTaskMemAlloc(sizeof(AM_MEDIA_TYPE)));
            if (!pmt) return E_OUTOFMEMORY;
            if (FAILED(fill_media_type(pmt, kPresets[m_index++]))) {
                CoTaskMemFree(pmt);
                return E_OUTOFMEMORY;
            }
            ppMediaTypes[fetched++] = pmt;
        }
        if (pcFetched) *pcFetched = fetched;
        return (fetched == cMediaTypes) ? S_OK : S_FALSE;
    }

    HRESULT STDMETHODCALLTYPE Skip(ULONG cMediaTypes) override {
        m_index += static_cast<int>(cMediaTypes);
        return (m_index <= kPresetCount) ? S_OK : S_FALSE;
    }

    HRESULT STDMETHODCALLTYPE Reset() override {
        m_index = 0;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE Clone(IEnumMediaTypes** ppEnum) override {
        if (!ppEnum) return E_POINTER;
        *ppEnum = new KoeStreamEnumMediaTypes(m_index);
        return S_OK;
    }

private:
    std::atomic<ULONG> m_ref{ 1 };
    int m_index = 0;
};

class KoeStreamVcamPin final : public IPin, public IAMStreamConfig, public IKsPropertySet, public IQualityControl {
public:
    explicit KoeStreamVcamPin(KoeStreamVcamFilter* owner) : m_owner(owner) {
        fill_media_type(&m_mt, kPresets[0]);
        g_dllRefCount++;
    }
    ~KoeStreamVcamPin() {
        stop_streaming();
        disconnect_internal();
        free_media_type_fields(m_mt);
        g_dllRefCount--;
    }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_IPin) {
            *ppv = static_cast<IPin*>(this);
        } else if (riid == IID_IAMStreamConfig) {
            *ppv = static_cast<IAMStreamConfig*>(this);
        } else if (riid == IID_IKsPropertySet) {
            *ppv = static_cast<IKsPropertySet*>(this);
        } else if (riid == IID_IQualityControl) {
            *ppv = static_cast<IQualityControl*>(this);
        } else {
            *ppv = nullptr;
            return E_NOINTERFACE;
        }
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++m_ref; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG r = --m_ref;
        if (r == 0) delete this;
        return r;
    }

    // IPin
    HRESULT STDMETHODCALLTYPE Connect(IPin* pReceivePin, const AM_MEDIA_TYPE* pmt) override {
        if (!pReceivePin) return E_POINTER;
        std::lock_guard<std::mutex> lock(m_mutex);
        if (m_connected) return VFW_E_ALREADY_CONNECTED;

        AM_MEDIA_TYPE chosen = {};
        if (pmt && pmt->majortype == MEDIATYPE_Video &&
            (pmt->subtype == MEDIASUBTYPE_RGB32 || pmt->subtype == MEDIASUBTYPE_RGB24) &&
            pmt->formattype == FORMAT_VideoInfo && pmt->pbFormat) {
            copy_media_type(&chosen, pmt);
        } else {
            fill_media_type(&chosen, m_preset);
        }

        HRESULT hr = pReceivePin->ReceiveConnection(this, &chosen);
        if (FAILED(hr)) {
            free_media_type_fields(chosen);
            return hr;
        }

        IMemInputPin* input_pin = nullptr;
        if (FAILED(pReceivePin->QueryInterface(IID_IMemInputPin, reinterpret_cast<void**>(&input_pin)))) {
            free_media_type_fields(chosen);
            return E_NOINTERFACE;
        }

        IMemAllocator* alloc = nullptr;
        if (FAILED(input_pin->GetAllocator(&alloc)) || !alloc) {
            if (FAILED(CoCreateInstance(CLSID_MemoryAllocator, nullptr, CLSCTX_INPROC_SERVER,
                                        IID_IMemAllocator, reinterpret_cast<void**>(&alloc)))) {
                input_pin->Release();
                free_media_type_fields(chosen);
                return E_FAIL;
            }
        }

        auto* vih = reinterpret_cast<VIDEOINFOHEADER*>(chosen.pbFormat);
        ALLOCATOR_PROPERTIES req = {};
        ALLOCATOR_PROPERTIES actual = {};
        req.cBuffers = 2;
        req.cbBuffer = static_cast<long>(vih->bmiHeader.biSizeImage ? vih->bmiHeader.biSizeImage : 1920 * 1080 * 4);
        req.cbAlign = 1;
        req.cbPrefix = 0;
        alloc->SetProperties(&req, &actual);
        input_pin->NotifyAllocator(alloc, FALSE);

        m_connected = pReceivePin;
        m_connected->AddRef();
        m_input = input_pin;
        m_allocator = alloc;
        free_media_type_fields(m_mt);
        m_mt = chosen;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE ReceiveConnection(IPin*, const AM_MEDIA_TYPE*) override {
        return E_UNEXPECTED;
    }

    HRESULT STDMETHODCALLTYPE Disconnect() override {
        std::lock_guard<std::mutex> lock(m_mutex);
        stop_streaming_locked();
        disconnect_internal();
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE ConnectedTo(IPin** pPin) override {
        if (!pPin) return E_POINTER;
        std::lock_guard<std::mutex> lock(m_mutex);
        if (!m_connected) { *pPin = nullptr; return VFW_E_NOT_CONNECTED; }
        *pPin = m_connected;
        m_connected->AddRef();
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE ConnectionMediaType(AM_MEDIA_TYPE* pmt) override {
        if (!pmt) return E_POINTER;
        std::lock_guard<std::mutex> lock(m_mutex);
        if (!m_connected) return VFW_E_NOT_CONNECTED;
        return copy_media_type(pmt, &m_mt);
    }

    HRESULT STDMETHODCALLTYPE QueryPinInfo(PIN_INFO* pInfo) override;
    HRESULT STDMETHODCALLTYPE QueryDirection(PIN_DIRECTION* pPinDir) override {
        if (!pPinDir) return E_POINTER;
        *pPinDir = PINDIR_OUTPUT;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE QueryId(LPWSTR* Id) override {
        if (!Id) return E_POINTER;
        size_t bytes = (wcslen(kPinName) + 1) * sizeof(WCHAR);
        *Id = static_cast<LPWSTR>(CoTaskMemAlloc(bytes));
        if (!*Id) return E_OUTOFMEMORY;
        memcpy(*Id, kPinName, bytes);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE QueryAccept(const AM_MEDIA_TYPE* pmt) override {
        if (!pmt) return E_POINTER;
        if (pmt->majortype == MEDIATYPE_Video &&
            (pmt->subtype == MEDIASUBTYPE_RGB32 || pmt->subtype == MEDIASUBTYPE_RGB24)) {
            return S_OK;
        }
        return S_FALSE;
    }
    HRESULT STDMETHODCALLTYPE EnumMediaTypes(IEnumMediaTypes** ppEnum) override {
        if (!ppEnum) return E_POINTER;
        *ppEnum = new KoeStreamEnumMediaTypes();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE QueryInternalConnections(IPin**, ULONG*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE EndOfStream() override { return S_OK; }
    HRESULT STDMETHODCALLTYPE BeginFlush() override { return S_OK; }
    HRESULT STDMETHODCALLTYPE EndFlush() override { return S_OK; }
    HRESULT STDMETHODCALLTYPE NewSegment(REFERENCE_TIME, REFERENCE_TIME, double) override { return S_OK; }

    // IAMStreamConfig
    HRESULT STDMETHODCALLTYPE SetFormat(AM_MEDIA_TYPE* pmt) override {
        if (!pmt) return E_POINTER;
        if (pmt->majortype != MEDIATYPE_Video || !pmt->pbFormat || pmt->formattype != FORMAT_VideoInfo) {
            return VFW_E_INVALIDMEDIATYPE;
        }
        auto* vih = reinterpret_cast<VIDEOINFOHEADER*>(pmt->pbFormat);
        std::lock_guard<std::mutex> lock(m_mutex);
        m_preset.width = vih->bmiHeader.biWidth;
        m_preset.height = abs(vih->bmiHeader.biHeight);
        m_preset.bits = vih->bmiHeader.biBitCount ? vih->bmiHeader.biBitCount : 32;
        m_preset.fps = (vih->AvgTimePerFrame > 0) ? static_cast<int>(10000000LL / vih->AvgTimePerFrame) : 30;
        free_media_type_fields(m_mt);
        copy_media_type(&m_mt, pmt);
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE GetFormat(AM_MEDIA_TYPE** ppmt) override {
        if (!ppmt) return E_POINTER;
        std::lock_guard<std::mutex> lock(m_mutex);
        auto* pmt = static_cast<AM_MEDIA_TYPE*>(CoTaskMemAlloc(sizeof(AM_MEDIA_TYPE)));
        if (!pmt) return E_OUTOFMEMORY;
        HRESULT hr = copy_media_type(pmt, &m_mt);
        if (FAILED(hr)) { CoTaskMemFree(pmt); return hr; }
        *ppmt = pmt;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE GetNumberOfCapabilities(int* piCount, int* piSize) override {
        if (!piCount || !piSize) return E_POINTER;
        *piCount = kPresetCount;
        *piSize = sizeof(VIDEO_STREAM_CONFIG_CAPS);
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE GetStreamCaps(int iIndex, AM_MEDIA_TYPE** ppmt, BYTE* pSCC) override {
        if (!ppmt || !pSCC) return E_POINTER;
        if (iIndex < 0 || iIndex >= kPresetCount) return S_FALSE;
        auto* pmt = static_cast<AM_MEDIA_TYPE*>(CoTaskMemAlloc(sizeof(AM_MEDIA_TYPE)));
        if (!pmt) return E_OUTOFMEMORY;
        HRESULT hr = fill_media_type(pmt, kPresets[iIndex]);
        if (FAILED(hr)) { CoTaskMemFree(pmt); return hr; }
        *ppmt = pmt;

        auto* scc = reinterpret_cast<VIDEO_STREAM_CONFIG_CAPS*>(pSCC);
        ZeroMemory(scc, sizeof(VIDEO_STREAM_CONFIG_CAPS));
        scc->guid = FORMAT_VideoInfo;
        scc->InputSize.cx = kPresets[iIndex].width;
        scc->InputSize.cy = kPresets[iIndex].height;
        scc->MinOutputSize = scc->InputSize;
        scc->MaxOutputSize = scc->InputSize;
        scc->OutputGranularityX = 1;
        scc->OutputGranularityY = 1;
        scc->MinFrameInterval = 10000000LL / 60;
        scc->MaxFrameInterval = 10000000LL / 15;
        return S_OK;
    }

    // IKsPropertySet (exposes PIN_CATEGORY_CAPTURE for OBS/Zoom/Meet/Teams)
    HRESULT STDMETHODCALLTYPE Set(REFGUID, DWORD, LPVOID, DWORD, LPVOID, DWORD) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE Get(REFGUID guidPropSet, DWORD dwPropID, LPVOID, DWORD,
                                  LPVOID pPropData, DWORD cbPropData, DWORD* pcbReturned) override {
        if (guidPropSet != AMPROPSETID_Pin || dwPropID != AMPROPERTY_PIN_CATEGORY) {
            return E_PROP_SET_UNSUPPORTED;
        }
        if (pcbReturned) *pcbReturned = sizeof(GUID);
        if (!pPropData) return S_OK;
        if (cbPropData < sizeof(GUID)) return E_UNEXPECTED;
        *reinterpret_cast<GUID*>(pPropData) = PIN_CATEGORY_CAPTURE;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE QuerySupported(REFGUID guidPropSet, DWORD dwPropID, DWORD* pTypeSupport) override {
        if (guidPropSet == AMPROPSETID_Pin && dwPropID == AMPROPERTY_PIN_CATEGORY) {
            if (pTypeSupport) *pTypeSupport = KSPROPERTY_SUPPORT_GET;
            return S_OK;
        }
        return E_PROP_SET_UNSUPPORTED;
    }

    // IQualityControl
    HRESULT STDMETHODCALLTYPE Notify(IBaseFilter*, Quality) override { return S_OK; }
    HRESULT STDMETHODCALLTYPE SetSink(IQualityControl*) override { return S_OK; }

    void start_streaming() {
        std::lock_guard<std::mutex> lock(m_mutex);
        if (m_streaming.load() || !m_allocator || !m_input) return;
        m_allocator->Commit();
        m_streaming.store(true);
        m_thread = std::thread(&KoeStreamVcamPin::stream_loop, this);
    }

    void stop_streaming() {
        std::lock_guard<std::mutex> lock(m_mutex);
        stop_streaming_locked();
    }

private:
    void stop_streaming_locked() {
        m_streaming.store(false);
        if (m_allocator) m_allocator->Decommit();
        if (m_thread.joinable()) m_thread.join();
    }

    void disconnect_internal() {
        if (m_input) { m_input->Release(); m_input = nullptr; }
        if (m_allocator) { m_allocator->Release(); m_allocator = nullptr; }
        if (m_connected) { m_connected->Release(); m_connected = nullptr; }
    }

    void stream_loop() {
        timeBeginPeriod(1);
        SharedMemFrameReader reader;
        REFERENCE_TIME rt = 0;

        int w = 1920, h = 1080, fps = 30, bits = 32;
        {
            std::lock_guard<std::mutex> lock(m_mutex);
            if (m_mt.pbFormat) {
                auto* vih = reinterpret_cast<VIDEOINFOHEADER*>(m_mt.pbFormat);
                w = vih->bmiHeader.biWidth;
                h = abs(vih->bmiHeader.biHeight);
                bits = vih->bmiHeader.biBitCount ? vih->bmiHeader.biBitCount : 32;
                if (vih->AvgTimePerFrame > 0) fps = static_cast<int>(10000000LL / vih->AvgTimePerFrame);
            }
        }
        const REFERENCE_TIME frame_dur = 10000000LL / (fps > 0 ? fps : 30);
        const DWORD frame_ms = static_cast<DWORD>(1000 / (fps > 0 ? fps : 30));

        while (m_streaming.load()) {
            const DWORD t0 = timeGetTime();
            IMediaSample* sample = nullptr;
            if (m_allocator && SUCCEEDED(m_allocator->GetBuffer(&sample, nullptr, nullptr, 0)) && sample) {
                BYTE* ptr = nullptr;
                const long capacity = sample->GetSize();
                const long needed = static_cast<long>(w * h * (bits / 8));
                if (SUCCEEDED(sample->GetPointer(&ptr)) && ptr && capacity >= needed) {
                    if (!reader.read_frame(ptr, w, h, bits)) {
                        fill_standby_frame(ptr, w, h, bits);
                    }
                    sample->SetActualDataLength(needed);
                    sample->SetSyncPoint(TRUE);
                    REFERENCE_TIME start = rt;
                    REFERENCE_TIME stop = rt + frame_dur;
                    sample->SetTime(&start, &stop);
                    rt = stop;
                    if (m_input) m_input->Receive(sample);
                }
                sample->Release();
            }
            const DWORD elapsed = timeGetTime() - t0;
            if (elapsed < frame_ms) Sleep(frame_ms - elapsed);
        }

        timeEndPeriod(1);
    }

    std::atomic<ULONG> m_ref{ 1 };
    std::mutex m_mutex;
    KoeStreamVcamFilter* m_owner = nullptr;
    IPin* m_connected = nullptr;
    IMemInputPin* m_input = nullptr;
    IMemAllocator* m_allocator = nullptr;
    AM_MEDIA_TYPE m_mt = {};
    VideoFormatPreset m_preset = kPresets[0];
    std::atomic<bool> m_streaming{ false };
    std::thread m_thread;
};

class KoeStreamEnumPins final : public IEnumPins {
public:
    explicit KoeStreamEnumPins(IPin* pin, int index = 0) : m_pin(pin), m_index(index) {
        if (m_pin) m_pin->AddRef();
        g_dllRefCount++;
    }
    ~KoeStreamEnumPins() {
        if (m_pin) m_pin->Release();
        g_dllRefCount--;
    }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_IEnumPins) {
            *ppv = static_cast<IEnumPins*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++m_ref; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG r = --m_ref;
        if (r == 0) delete this;
        return r;
    }

    HRESULT STDMETHODCALLTYPE Next(ULONG cPins, IPin** ppPins, ULONG* pcFetched) override {
        if (!ppPins) return E_POINTER;
        ULONG fetched = 0;
        if (cPins > 0 && m_index == 0 && m_pin) {
            ppPins[0] = m_pin;
            m_pin->AddRef();
            m_index = 1;
            fetched = 1;
        }
        if (pcFetched) *pcFetched = fetched;
        return (fetched == cPins) ? S_OK : S_FALSE;
    }
    HRESULT STDMETHODCALLTYPE Skip(ULONG cPins) override {
        m_index += static_cast<int>(cPins);
        return (m_index <= 1) ? S_OK : S_FALSE;
    }
    HRESULT STDMETHODCALLTYPE Reset() override { m_index = 0; return S_OK; }
    HRESULT STDMETHODCALLTYPE Clone(IEnumPins** ppEnum) override {
        if (!ppEnum) return E_POINTER;
        *ppEnum = new KoeStreamEnumPins(m_pin, m_index);
        return S_OK;
    }

private:
    std::atomic<ULONG> m_ref{ 1 };
    IPin* m_pin = nullptr;
    int m_index = 0;
};

class KoeStreamVcamFilter final : public IBaseFilter, public IAMFilterMiscFlags {
public:
    KoeStreamVcamFilter() {
        m_pin = new KoeStreamVcamPin(this);
        g_dllRefCount++;
    }
    ~KoeStreamVcamFilter() {
        if (m_pin) { m_pin->stop_streaming(); m_pin->Release(); m_pin = nullptr; }
        if (m_graph) { m_graph->Release(); m_graph = nullptr; }
        if (m_clock) { m_clock->Release(); m_clock = nullptr; }
        g_dllRefCount--;
    }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_IPersist || riid == IID_IMediaFilter || riid == IID_IBaseFilter) {
            *ppv = static_cast<IBaseFilter*>(this);
        } else if (riid == IID_IAMFilterMiscFlags) {
            *ppv = static_cast<IAMFilterMiscFlags*>(this);
        } else {
            *ppv = nullptr;
            return E_NOINTERFACE;
        }
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++m_ref; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG r = --m_ref;
        if (r == 0) delete this;
        return r;
    }

    // IPersist
    HRESULT STDMETHODCALLTYPE GetClassID(CLSID* pClsID) override {
        if (!pClsID) return E_POINTER;
        *pClsID = CLSID_KoeStreamVcam;
        return S_OK;
    }

    // IMediaFilter
    HRESULT STDMETHODCALLTYPE Stop() override {
        m_state = State_Stopped;
        if (m_pin) m_pin->stop_streaming();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Pause() override {
        m_state = State_Paused;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Run(REFERENCE_TIME) override {
        m_state = State_Running;
        if (m_pin) m_pin->start_streaming();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetState(DWORD, FILTER_STATE* State) override {
        if (!State) return E_POINTER;
        *State = m_state;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetSyncSource(IReferenceClock* pClock) override {
        if (m_clock) m_clock->Release();
        m_clock = pClock;
        if (m_clock) m_clock->AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetSyncSource(IReferenceClock** pClock) override {
        if (!pClock) return E_POINTER;
        *pClock = m_clock;
        if (m_clock) m_clock->AddRef();
        return S_OK;
    }

    // IBaseFilter
    HRESULT STDMETHODCALLTYPE EnumPins(IEnumPins** ppEnum) override {
        if (!ppEnum) return E_POINTER;
        *ppEnum = new KoeStreamEnumPins(m_pin);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE FindPin(LPCWSTR Id, IPin** ppPin) override {
        if (!ppPin) return E_POINTER;
        if (Id && wcscmp(Id, kPinName) == 0 && m_pin) {
            *ppPin = m_pin;
            m_pin->AddRef();
            return S_OK;
        }
        *ppPin = nullptr;
        return VFW_E_NOT_FOUND;
    }
    HRESULT STDMETHODCALLTYPE QueryFilterInfo(FILTER_INFO* pInfo) override {
        if (!pInfo) return E_POINTER;
        wcscpy_s(pInfo->achName, kFilterName);
        pInfo->pGraph = m_graph;
        if (m_graph) m_graph->AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE JoinFilterGraph(IFilterGraph* pGraph, LPCWSTR) override {
        if (m_graph) m_graph->Release();
        m_graph = pGraph;
        if (m_graph) m_graph->AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE QueryVendorInfo(LPWSTR* pVendorInfo) override {
        if (!pVendorInfo) return E_POINTER;
        return E_NOTIMPL;
    }

    // IAMFilterMiscFlags
    ULONG STDMETHODCALLTYPE GetMiscFlags() override {
        return AM_FILTER_MISC_FLAGS_IS_SOURCE;
    }

private:
    std::atomic<ULONG> m_ref{ 1 };
    FILTER_STATE m_state = State_Stopped;
    IFilterGraph* m_graph = nullptr;
    IReferenceClock* m_clock = nullptr;
    KoeStreamVcamPin* m_pin = nullptr;
};

HRESULT STDMETHODCALLTYPE KoeStreamVcamPin::QueryPinInfo(PIN_INFO* pInfo) {
    if (!pInfo) return E_POINTER;
    pInfo->pFilter = m_owner;
    if (m_owner) m_owner->AddRef();
    pInfo->dir = PINDIR_OUTPUT;
    wcscpy_s(pInfo->achName, kPinName);
    return S_OK;
}

class KoeStreamClassFactory final : public IClassFactory {
public:
    KoeStreamClassFactory() { g_dllRefCount++; }
    ~KoeStreamClassFactory() { g_dllRefCount--; }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_IClassFactory) {
            *ppv = static_cast<IClassFactory*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++m_ref; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG r = --m_ref;
        if (r == 0) delete this;
        return r;
    }

    HRESULT STDMETHODCALLTYPE CreateInstance(IUnknown* pUnkOuter, REFIID riid, void** ppv) override {
        if (pUnkOuter) return CLASS_E_NOAGGREGATION;
        auto* filter = new KoeStreamVcamFilter();
        HRESULT hr = filter->QueryInterface(riid, ppv);
        filter->Release();
        return hr;
    }
    HRESULT STDMETHODCALLTYPE LockServer(BOOL fLock) override {
        if (fLock) g_dllRefCount++; else g_dllRefCount--;
        return S_OK;
    }

private:
    std::atomic<ULONG> m_ref{ 1 };
};

BOOL APIENTRY DllMain(HMODULE hModule, DWORD ul_reason_for_call, LPVOID) {
    if (ul_reason_for_call == DLL_PROCESS_ATTACH) {
        g_hModule = hModule;
        DisableThreadLibraryCalls(hModule);
    }
    return TRUE;
}

STDAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, LPVOID* ppv) {
    if (rclsid != CLSID_KoeStreamVcam) return CLASS_E_CLASSNOTAVAILABLE;
    auto* factory = new KoeStreamClassFactory();
    HRESULT hr = factory->QueryInterface(riid, ppv);
    factory->Release();
    return hr;
}

STDAPI DllCanUnloadNow() {
    return (g_dllRefCount.load() == 0) ? S_OK : S_FALSE;
}

STDAPI DllRegisterServer() {
    WCHAR dll_path[MAX_PATH] = { 0 };
    if (!GetModuleFileNameW(g_hModule, dll_path, MAX_PATH)) {
        return E_FAIL;
    }

    static const uint8_t filter_data[88] = {
        0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x30, 0x70, 0x69, 0x33, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x30, 0x74, 0x79, 0x33, 0x00, 0x00, 0x00, 0x00,
        0x38, 0x00, 0x00, 0x00, 0x48, 0x00, 0x00, 0x00, 0x76, 0x69, 0x64, 0x73, 0x00, 0x00, 0x10, 0x00,
        0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    };

    HKEY hKey = nullptr;
    WCHAR subkey[256];

    swprintf_s(subkey, 256, L"Software\\Classes\\CLSID\\%s", kClsidStr);
    if (RegCreateKeyExW(HKEY_CURRENT_USER, subkey, 0, nullptr, 0, KEY_WRITE, nullptr, &hKey, nullptr) == ERROR_SUCCESS) {
        RegSetValueExW(hKey, nullptr, 0, REG_SZ, reinterpret_cast<const BYTE*>(kFilterName),
                       static_cast<DWORD>((wcslen(kFilterName) + 1) * sizeof(WCHAR)));
        RegCloseKey(hKey);
    }

    swprintf_s(subkey, 256, L"Software\\Classes\\CLSID\\%s\\InprocServer32", kClsidStr);
    if (RegCreateKeyExW(HKEY_CURRENT_USER, subkey, 0, nullptr, 0, KEY_WRITE, nullptr, &hKey, nullptr) == ERROR_SUCCESS) {
        RegSetValueExW(hKey, nullptr, 0, REG_SZ, reinterpret_cast<const BYTE*>(dll_path),
                       static_cast<DWORD>((wcslen(dll_path) + 1) * sizeof(WCHAR)));
        const WCHAR* threading = L"Both";
        RegSetValueExW(hKey, L"ThreadingModel", 0, REG_SZ, reinterpret_cast<const BYTE*>(threading),
                       static_cast<DWORD>((wcslen(threading) + 1) * sizeof(WCHAR)));
        RegCloseKey(hKey);
    }

    swprintf_s(subkey, 256,
               L"Software\\Classes\\CLSID\\{860BB310-5D01-11d0-BD3B-00A0C911CE86}\\Instance\\%s",
               kClsidStr);
    if (RegCreateKeyExW(HKEY_CURRENT_USER, subkey, 0, nullptr, 0, KEY_WRITE, nullptr, &hKey, nullptr) == ERROR_SUCCESS) {
        RegSetValueExW(hKey, L"FriendlyName", 0, REG_SZ, reinterpret_cast<const BYTE*>(kFilterName),
                       static_cast<DWORD>((wcslen(kFilterName) + 1) * sizeof(WCHAR)));
        RegSetValueExW(hKey, L"CLSID", 0, REG_SZ, reinterpret_cast<const BYTE*>(kClsidStr),
                       static_cast<DWORD>((wcslen(kClsidStr) + 1) * sizeof(WCHAR)));
        RegSetValueExW(hKey, L"FilterData", 0, REG_BINARY, filter_data, sizeof(filter_data));
        RegCloseKey(hKey);
    }
    return S_OK;
}

STDAPI DllUnregisterServer() {
    WCHAR subkey[256];
    swprintf_s(subkey, 256,
               L"Software\\Classes\\CLSID\\{860BB310-5D01-11d0-BD3B-00A0C911CE86}\\Instance\\%s",
               kClsidStr);
    RegDeleteKeyW(HKEY_CURRENT_USER, subkey);
    swprintf_s(subkey, 256, L"Software\\Classes\\CLSID\\%s\\InprocServer32", kClsidStr);
    RegDeleteKeyW(HKEY_CURRENT_USER, subkey);
    swprintf_s(subkey, 256, L"Software\\Classes\\CLSID\\%s", kClsidStr);
    RegDeleteKeyW(HKEY_CURRENT_USER, subkey);
    return S_OK;
}
