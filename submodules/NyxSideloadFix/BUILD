load("@rules_cc//cc:objc_library.bzl", "objc_library")

# NyxGram: the sideload fix linked into the app (see Sources/NyxSideloadFix.m).
# alwayslink: nothing references its symbols; only its load-time constructor matters.
objc_library(
    name = "NyxSideloadFix",
    srcs = [
        "Sources/fishhook.c",
        "Sources/fishhook.h",
    ],
    non_arc_srcs = [
        "Sources/NyxSideloadFix.m",
    ],
    sdk_frameworks = [
        "Foundation",
        "Security",
    ],
    alwayslink = True,
    visibility = [
        "//visibility:public",
    ],
)
