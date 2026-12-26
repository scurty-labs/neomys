#ifndef NEOMYS_BASIS_WRAPPER_H
#define NEOMYS_BASIS_WRAPPER_H

#ifdef __cplusplus
extern "C" {
#endif

// Opens a KTX2 container that uses Basis Universal (ETC1S/BasisLZ or UASTC) data.
// Returns a handle, or NULL with a message in err.
void* neomys_basis_ktx2_open(const void* data, unsigned int size, void* err, unsigned int err_size);
void neomys_basis_ktx2_close(void* handle);

unsigned int neomys_basis_ktx2_width(void* handle);
unsigned int neomys_basis_ktx2_height(void* handle);
unsigned int neomys_basis_ktx2_levels(void* handle);
unsigned int neomys_basis_ktx2_layers(void* handle);
unsigned int neomys_basis_ktx2_faces(void* handle);
int neomys_basis_ktx2_srgb(void* handle);
int neomys_basis_ktx2_has_alpha(void* handle);
int neomys_basis_ktx2_has_two_channels(void* handle);

// Transcodes one mip level. target: 0 = BC7 RGBA, 1 = BC5 RG, 2 = BC1 RGB.
// out_size is the byte capacity of out. Returns 1 on success, 0 on failure.
int neomys_basis_ktx2_transcode(void* handle, unsigned int level, unsigned int target,
    void* out, unsigned int out_size, void* err, unsigned int err_size);

#ifdef __cplusplus
}
#endif

#endif
