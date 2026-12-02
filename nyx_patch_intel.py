#!/usr/bin/env python3
"""NyxGram CI on an Intel mac: MODULE.bazel pins the arm64-only WASI SDK for macOS
(the call-core wasm genrule then dies with "Bad CPU type"). Switch it to the
x86_64 build of the same release (sha256 from the wasi-sdk-33 release assets)."""
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "MODULE.bazel"
ARM = ("wasi-sdk-33.0-arm64-macos", "85c997a2665ead91673b5bb88b7d0df3fc8900df3bfa244f720d478187bbdc78")
X86 = ("wasi-sdk-33.0-x86_64-macos", "18f3f201ba9734e6a4455b0b6410690395a55e9ffa9f6f5066f66083a94b93b3")
src = open(path, encoding="utf-8").read()
if X86[0] in src and ARM[0] not in src:
    print("MODULE.bazel: wasi sdk already x86_64")
elif src.count(ARM[0]) == 2 and src.count(ARM[1]) == 1:
    open(path, "w", encoding="utf-8").write(src.replace(ARM[0], X86[0]).replace(ARM[1], X86[1]))
    print("MODULE.bazel: wasi sdk arm64 -> x86_64")
else:
    sys.exit("MODULE.bazel: wasi_sdk_macos entry not found, update nyx_patch_intel.py")
