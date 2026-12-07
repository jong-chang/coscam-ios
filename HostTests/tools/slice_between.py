#!/usr/bin/env python3
"""製品ソースの一部（START の位置から END の直前まで）をそのまま切り出し、先頭に import Foundation を付ける。
R25〜R30 の各テストが使っていた切り出し方と同じ。使い方: slice_between.py SOURCE START END OUT"""
import sys

source, start, end, out = sys.argv[1:5]
text = open(source).read()
a = text.index(start)
b = text.index(end)
open(out, "w").write("import Foundation\n" + text[a:b])
