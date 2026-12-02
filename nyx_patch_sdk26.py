#!/usr/bin/env python3
"""NyxGram CI: the code targets the iOS 27.1 SDK (Xcode 27), GitHub only has Xcode 26.
UIView.reservedRegions(kind:) does not exist in the iOS 26 SDK, so its two callers
(iPhone Duo fold/occlusion regions) fall back to their pre-27.1 behaviour."""
import sys

PATCHES = {
    "submodules/Display/Source/ReservedArea.swift": (
        """    if #available(iOS 27.1, *) {
        return view.reservedRegions(kind: .occlusion).filter(\\.isActive).map(\\.frame)
    }
""",
        """    // nyx: built with the iOS 26 SDK, reservedRegions(kind:) is unavailable
"""),
    "submodules/Display/Source/WindowContent.swift": (
        """        if #available(iOS 27.1, *) {
            return self.eventView.reservedRegions(kind: .division).first(where: \\.isActive)?.frame
        }
""",
        """        // nyx: built with the iOS 26 SDK, reservedRegions(kind:) is unavailable
"""),
}

root = sys.argv[1] if len(sys.argv) > 1 else "."
for rel, (old, new) in PATCHES.items():
    path = f"{root}/{rel}"
    src = open(path, encoding="utf-8").read()
    if new in src and old not in src:
        print(f"{rel}: already patched")
    elif src.count(old) == 1:
        open(path, "w", encoding="utf-8").write(src.replace(old, new))
        print(f"{rel}: reservedRegions -> fallback")
    else:
        sys.exit(f"{rel}: reservedRegions block not found, update nyx_patch_sdk26.py")
