# BMFont packed multi-page fixture provenance

`bmfont_packed.fnt`, `bmfont_packed_0.png` and `bmfont_packed_1.png` are an unmodified export
from AngelCode Bitmap Font Generator (BMFont) 1.14a.

- Source font: `shrew/neomys/assets/fonts/DejaVuSans.ttf`, SHA-256
  `6038a160b491e121c1f12c7bccb4a9c8730296e3adc1086a059404ed84b7451c`. The exported glyph pages
  are derived from that font and carry the DejaVu license, copied here as `LICENSE.txt`. BMFont
  is only the export tool.
- Exporter: official BMFont 1.14a from
  `https://angelcode.com/products/bmfont/bmfont1.14a.zip`, run with `bmfont64.com` under Wine:
  `wine bmfont64.com -c bmfont_packed.bmfc -o bmfont_packed.fnt`.
- Configuration: set `fontFile` to the absolute path of `shrew/neomys/assets/fonts/DejaVuSans.ttf`
  (prefix it with the Wine `Z:` drive when running under Wine). The remaining `.bmfc` contents:

```ini
fileVersion=1
fontName=DejaVu Sans
fontFile=Z:\path\to\shrew\neomys\assets\fonts\DejaVuSans.ttf
charSet=0
fontSize=24
aa=1
scaleH=100
useSmoothing=1
isBold=0
isItalic=0
useUnicode=1
disableBoxChars=1
outputInvalidCharGlyph=0
dontIncludeKerningPairs=0
useHinting=1
renderFromOutline=0
useClearType=0
paddingDown=0
paddingUp=0
paddingRight=0
paddingLeft=0
spacingHoriz=1
spacingVert=1
useFixedHeight=0
forceZero=0
outWidth=64
outHeight=64
outBitDepth=32
fontDescFormat=0
fourChnlPacked=1
textureFormat=png
textureCompression=0
alphaChnl=0
redChnl=0
greenChnl=0
blueChnl=0
invA=0
invR=0
invG=0
invB=0
outlineThickness=0
chars=32-126
```

- Result: two 64x64 pages. Page 0 uses blue, green, red and alpha channels. Page 1 uses its blue
  channel for `*` and `s`. BMFont writes `chnl=1` (blue), `2` (green), `4` (red) or `8` (alpha)
  on each `char` line; it does not use `chnl=15` in packed output.
- SHA-256:
  - `bmfont_packed.fnt`:
    `c7c1df0b3563a22ef467b8d8726166d461c6f7ada09d0ec4208e6b361de494f1`
  - `bmfont_packed_0.png`:
    `db56ce52f784fe4483e170b32cc31c0b2c431052a43a678d8623f61f62be5ad8`
  - `bmfont_packed_1.png`:
    `55030c76e835d3bcf2da962cf87adb355dbda6f617df90b8b8936c5bbdc6c68a`
