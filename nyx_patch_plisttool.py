#!/usr/bin/env python3
"""NyxGram CI: the bundled fake-codesigning provisioning profiles have expired.
rules_apple's plisttool refuses expired profiles; turn that check into a warning
so the build can finish (the IPA is re-signed by the user anyway)."""
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "build-system/bazel-rules/rules_apple/tools/plisttool/plisttool.py"
src = open(path, encoding="utf-8").read()
old = """    if expire and expire < datetime.datetime.now():
      raise PlistToolError(ENTITLEMENTS_PROFILE_HAS_EXPIRED % (
          self.target, expire.isoformat()))"""
new = """    if expire and expire < datetime.datetime.now():
      print('WARNING: ' + ENTITLEMENTS_PROFILE_HAS_EXPIRED % (
          self.target, expire.isoformat()), file=sys.stderr)  # nyx: expired fake profiles are OK"""
if new in src:
    print("plisttool: already patched")
elif old in src:
    open(path, "w", encoding="utf-8").write(src.replace(old, new, 1))
    print("plisttool: expiration check -> warning")
else:
    sys.exit("plisttool: expiration check not found, update nyx_patch_plisttool.py")
