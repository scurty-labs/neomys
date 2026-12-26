#include <cstdint>
#include <cstring>
#include <string>
#include <pthread.h>
#include "basisu_transcoder.h"

#define NB_EXPORT extern "C"

struct NeomysBasisKtx2 {
    basist::ktx2_transcoder transcoder;
    bool ready = false;
};

static pthread_once_t nb_init_once = PTHREAD_ONCE_INIT;

static void nb_basis_init() {
    basist::basisu_transcoder_init();
}

static void nb_set_error(void* raw_err, unsigned int err_size, const char* message) {
    if (!raw_err || err_size == 0) return;
    char* err = static_cast<char*>(raw_err);
    std::strncpy(err, message, err_size - 1);
    err[err_size - 1] = 0;
}

NB_EXPORT void* neomys_basis_ktx2_open(const void* data, unsigned int size, void* err, unsigned int err_size) {
    if (!data || size < 80) {
        nb_set_error(err, err_size, "KTX2 data is truncated");
        return nullptr;
    }
    pthread_once(&nb_init_once, nb_basis_init);
    NeomysBasisKtx2* handle = new NeomysBasisKtx2();
    if (!handle->transcoder.init(static_cast<const uint8_t*>(data), size)) {
        nb_set_error(err, err_size, "Basis KTX2 header is invalid or unsupported");
        delete handle;
        return nullptr;
    }
    if (!handle->transcoder.start_transcoding()) {
        nb_set_error(err, err_size, "Basis KTX2 transcoder initialisation failed");
        delete handle;
        return nullptr;
    }
    handle->ready = true;
    return handle;
}

NB_EXPORT void neomys_basis_ktx2_close(void* raw) {
    delete static_cast<NeomysBasisKtx2*>(raw);
}

NB_EXPORT unsigned int neomys_basis_ktx2_width(void* raw) {
    NeomysBasisKtx2* handle = static_cast<NeomysBasisKtx2*>(raw);
    return handle && handle->ready ? handle->transcoder.get_width() : 0;
}

NB_EXPORT unsigned int neomys_basis_ktx2_height(void* raw) {
    NeomysBasisKtx2* handle = static_cast<NeomysBasisKtx2*>(raw);
    return handle && handle->ready ? handle->transcoder.get_height() : 0;
}

NB_EXPORT unsigned int neomys_basis_ktx2_levels(void* raw) {
    NeomysBasisKtx2* handle = static_cast<NeomysBasisKtx2*>(raw);
    return handle && handle->ready ? handle->transcoder.get_levels() : 0;
}

NB_EXPORT unsigned int neomys_basis_ktx2_layers(void* raw) {
    NeomysBasisKtx2* handle = static_cast<NeomysBasisKtx2*>(raw);
    return handle && handle->ready ? handle->transcoder.get_layers() : 0;
}

NB_EXPORT unsigned int neomys_basis_ktx2_faces(void* raw) {
    NeomysBasisKtx2* handle = static_cast<NeomysBasisKtx2*>(raw);
    return handle && handle->ready ? handle->transcoder.get_faces() : 0;
}

NB_EXPORT int neomys_basis_ktx2_srgb(void* raw) {
    NeomysBasisKtx2* handle = static_cast<NeomysBasisKtx2*>(raw);
    return handle && handle->ready && handle->transcoder.is_srgb() ? 1 : 0;
}

NB_EXPORT int neomys_basis_ktx2_has_alpha(void* raw) {
    NeomysBasisKtx2* handle = static_cast<NeomysBasisKtx2*>(raw);
    return handle && handle->ready && handle->transcoder.get_has_alpha() ? 1 : 0;
}

NB_EXPORT int neomys_basis_ktx2_has_two_channels(void* raw) {
    NeomysBasisKtx2* handle = static_cast<NeomysBasisKtx2*>(raw);
    return handle && handle->ready && handle->transcoder.get_dfd_total_samples() == 2 ? 1 : 0;
}

// Target formats: 0 = BC7 RGBA, 1 = BC5 RG, 2 = BC1 RGB.
// Returns 1 on success, 0 on failure. out_size is in bytes.
NB_EXPORT int neomys_basis_ktx2_transcode(void* raw, unsigned int level, unsigned int target,
    void* out, unsigned int out_size, void* err, unsigned int err_size) {
    NeomysBasisKtx2* handle = static_cast<NeomysBasisKtx2*>(raw);
    if (!handle || !handle->ready) {
        nb_set_error(err, err_size, "Basis KTX2 transcoder is not open");
        return 0;
    }
    if (!out || out_size == 0) {
        nb_set_error(err, err_size, "Basis KTX2 output buffer is empty");
        return 0;
    }
    basist::transcoder_texture_format fmt = basist::transcoder_texture_format::cTFBC7_RGBA;
    if (target == 1) fmt = basist::transcoder_texture_format::cTFBC5_RG;
    else if (target == 2) fmt = basist::transcoder_texture_format::cTFBC1_RGB;
    uint32_t blocks = out_size / 16;
    // Convert byte capacity to the API's block-or-pixel count for the requested format.
    if (target == 2) blocks = out_size / 8;
    if (!handle->transcoder.transcode_image_level(level, 0, 0, out, blocks, fmt)) {
        nb_set_error(err, err_size, "Basis KTX2 transcoding failed");
        return 0;
    }
    return 1;
}

// The static archive is built without libgcc_eh (its unwinder uses TLS relocations that TinyCC
// cannot link). Exceptions are disabled in this build, so these unwinder entry points only need to
// exist for unused cleanup paths in the C++ runtime.
extern "C" {
// Avoid libstdc++ eh_globals.o: its TLS variable uses an addressing mode TinyCC cannot link.
// Exceptions are disabled, so no __cxa_eh_globals are ever inspected.
void* __cxa_get_globals() { static unsigned char dummy[128]; return dummy; }
void* __cxa_get_globals_fast() { return __cxa_get_globals(); }
void _Unwind_DeleteException(void*) {}
void* _Unwind_GetDataRelBase(void*) { return nullptr; }
unsigned long _Unwind_GetIPInfo(void*, int*) { return 0; }
void* _Unwind_GetLanguageSpecificData(void*) { return nullptr; }
unsigned long _Unwind_GetRegionStart(void*) { return 0; }
void* _Unwind_GetTextRelBase(void*) { return nullptr; }
void _Unwind_RaiseException(void*) { __builtin_trap(); }
void _Unwind_Resume(void*) { __builtin_trap(); }
void _Unwind_Resume_or_Rethrow(void*) { __builtin_trap(); }
void _Unwind_SetGR(void*, int, unsigned long) {}
void _Unwind_SetIP(void*, unsigned long) {}
}
