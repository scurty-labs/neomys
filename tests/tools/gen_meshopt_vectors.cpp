// Generates the byte vectors in tests/meshopt.v with the reference meshoptimizer implementation.
// Build against a meshoptimizer source checkout and its static library, for example:
//   g++ -std=c++11 -I/path/to/meshoptimizer/src gen_meshopt_vectors.cpp \
//       /path/to/meshoptimizer/build/libmeshoptimizer.a -o gen_meshopt_vectors
// The reference version used for the committed vectors is meshoptimizer 1.3.
#include <cstdio>
#include <cstring>

#include <meshoptimizer.h>

static void dump(const char* name, const unsigned char* p, size_t n) {
    printf("const %s = [", name);
    for (size_t i = 0; i < n; ++i) {
        if (i) {
            printf(", ");
        }
        printf("u8(0x%02x)", p[i]);
    }
    printf("]\n");
}

int main() {
    // Vertex format version 1: 4 vertices with a 16-byte stride.
    unsigned char raw[4 * 16];
    for (int i = 0; i < 4; ++i) {
        for (int j = 0; j < 16; ++j) {
            raw[i * 16 + j] = static_cast<unsigned char>(i * 17 + j * 3);
        }
    }
    unsigned char enc[1024];
    size_t en = meshopt_encodeVertexBufferLevel(enc, sizeof(enc), raw, 4, 16, 2, 1);
    dump("meshopt_v1_stream", enc, en);
    dump("meshopt_v1_raw", raw, sizeof(raw));

    // Vertex format version 0: same input and stride, no channel-rotation tail.
    unsigned char enc0[1024];
    size_t en0 = meshopt_encodeVertexBufferLevel(enc0, sizeof(enc0), raw, 4, 16, 2, 0);
    dump("meshopt_v0_stream", enc0, en0);
    dump("meshopt_v0_raw", raw, sizeof(raw));

    // Index sequence.
    unsigned int idx[6] = {0, 3, 1, 4, 2, 5};
    unsigned char iseq[256];
    size_t in = meshopt_encodeIndexSequence(iseq, sizeof(iseq), idx, 6);
    dump("meshopt_iseq_stream", iseq, in);
    unsigned int idec[6];
    meshopt_decodeIndexSequence(idec, 6, 4, iseq, in);
    dump("meshopt_iseq_expected", reinterpret_cast<unsigned char*>(idec), sizeof(idec));

    // Octahedral normals: four XYZ vectors plus the preserved W component. The encoder reads four
    // floats per element, so this array must contain count * 4 floats.
    float normals[4 * 4] = {0, 0, 1, 0, 0.6f, 0, 0.8f, 0, 0, 0.6f, 0.8f, 0, -0.6f, 0, 0.8f, 0};
    unsigned char oct[4 * 4];
    meshopt_encodeFilterOct(oct, 4, 4, 8, normals);
    unsigned char oct_dec[4 * 4];
    memcpy(oct_dec, oct, sizeof(oct));
    meshopt_decodeFilterOct(oct_dec, 4, 4);
    unsigned char oct_enc[256];
    size_t oct_n = meshopt_encodeVertexBufferLevel(oct_enc, sizeof(oct_enc), oct, 4, 4, 2, 0);
    dump("meshopt_oct_stream", oct_enc, oct_n);
    dump("meshopt_oct_expected", oct_dec, sizeof(oct_dec));

    // 16-bit octahedral normals.
    unsigned char oct16[4 * 8];
    meshopt_encodeFilterOct(oct16, 4, 8, 16, normals);
    unsigned char oct16_dec[4 * 8];
    memcpy(oct16_dec, oct16, sizeof(oct16));
    meshopt_decodeFilterOct(oct16_dec, 4, 8);
    unsigned char oct16_enc[256];
    size_t oct16_n = meshopt_encodeVertexBufferLevel(oct16_enc, sizeof(oct16_enc), oct16, 4, 8, 2, 0);
    dump("meshopt_oct16_stream", oct16_enc, oct16_n);
    dump("meshopt_oct16_expected", oct16_dec, sizeof(oct16_dec));

    // Quaternions: four XYZW values with a 16-bit component encoding.
    float quats[4 * 4] = {0, 0, 0, 1, 0.5f, 0, 0, 0.8660254f, 0, 0.5f, 0, 0.8660254f, 0, 0, 0.5f,
        0.8660254f};
    unsigned char quat[4 * 8];
    meshopt_encodeFilterQuat(quat, 4, 8, 16, quats);
    unsigned char quat_dec[4 * 8];
    memcpy(quat_dec, quat, sizeof(quat));
    meshopt_decodeFilterQuat(quat_dec, 4, 8);
    unsigned char quat_enc[256];
    size_t quat_n = meshopt_encodeVertexBufferLevel(quat_enc, sizeof(quat_enc), quat, 4, 8, 2, 0);
    dump("meshopt_quat_stream", quat_enc, quat_n);
    dump("meshopt_quat_expected", quat_dec, sizeof(quat_dec));

    // Colors: RGBA values.
    float colors[4 * 4] = {1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 1, 1, 1, 1, 1, 1};
    unsigned char col[4 * 4];
    meshopt_encodeFilterColor(col, 4, 4, 8, colors);
    unsigned char col_dec[4 * 4];
    memcpy(col_dec, col, sizeof(col));
    meshopt_decodeFilterColor(col_dec, 4, 4);
    unsigned char col_enc[256];
    size_t col_n = meshopt_encodeVertexBufferLevel(col_enc, sizeof(col_enc), col, 4, 4, 2, 0);
    dump("meshopt_color_stream", col_enc, col_n);
    dump("meshopt_color_expected", col_dec, sizeof(col_dec));

    // 16-bit colors.
    unsigned char col16[4 * 8];
    meshopt_encodeFilterColor(col16, 4, 8, 16, colors);
    unsigned char col16_dec[4 * 8];
    memcpy(col16_dec, col16, sizeof(col16));
    meshopt_decodeFilterColor(col16_dec, 4, 8);
    unsigned char col16_enc[256];
    size_t col16_n = meshopt_encodeVertexBufferLevel(col16_enc, sizeof(col16_enc), col16, 4, 8, 2, 0);
    dump("meshopt_color16_stream", col16_enc, col16_n);
    dump("meshopt_color16_expected", col16_dec, sizeof(col16_dec));

    // Exponential floats.
    float exps[4] = {1.0f, -2.0f, 0.5f, 100.0f};
    unsigned char expf[4 * 4];
    meshopt_encodeFilterExp(expf, 4, 4, 23, exps, meshopt_EncodeExpClamped);
    unsigned char exp_dec[4 * 4];
    memcpy(exp_dec, expf, sizeof(expf));
    meshopt_decodeFilterExp(exp_dec, 4, 4);
    unsigned char exp_enc[256];
    size_t exp_n = meshopt_encodeVertexBufferLevel(exp_enc, sizeof(exp_enc), expf, 4, 4, 2, 0);
    dump("meshopt_exp_stream", exp_enc, exp_n);
    dump("meshopt_exp_expected", exp_dec, sizeof(exp_dec));
    return 0;
}
