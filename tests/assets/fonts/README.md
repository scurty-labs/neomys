# Test fonts

`shrew_icons_test.ttf` is a small generated test face for icon and Nerd font coverage. It maps
space, `A`, `?` and the private-use codepoints U+E000 (square), U+E001 (play triangle) and
U+F015 (home) to simple solid glyphs. Tests bake subsets of these codepoints with `charset: ''`,
`extra_codepoints` and `codepoint_ranges`.
