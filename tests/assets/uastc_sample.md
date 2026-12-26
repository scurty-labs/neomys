# UASTC KTX2 fixture provenance

`uastc_sample.ktx2` is project-created test data. It is not a copy of a third-party image.

- Source image: `uastc_sample.png`, a synthetic 64x64 RGBA image with four 32x32 quadrants:
  red `(230, 30, 30)`, green `(30, 200, 50)`, blue `(30, 60, 230)` and light grey
  `(235, 235, 235)`. All alpha values are 255.
- Encoder: Basis Universal 2.50.0 `basisu` (Apache-2.0), built from the upstream source. Command:
  `basisu -uastc -ktx2 -ktx2_no_zstandard -srgb -mipmap -output_file uastc_sample.ktx2 uastc_sample.png`
- Output: UASTC LDR 4x4, 64x64, seven mip levels, sRGB, no KTX2 supercompression.
  The DFD color model byte is 166 (UASTC).
- `uastc_sample.ktx2` SHA-256:
  `f0750315bd7023c4d7b64aae1031e8b511203ac04d1ee47cdfccbfc1bf936238`
