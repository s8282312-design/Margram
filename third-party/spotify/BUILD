load(
    "@build_bazel_rules_apple//apple:apple.bzl",
    "apple_dynamic_xcframework_import",
)

apple_dynamic_xcframework_import(
    name = "SpotifyiOS",
    xcframework_imports = glob(["SpotifyiOS.xcframework/**"]),
    visibility = [
        "//visibility:public",
    ],
)
