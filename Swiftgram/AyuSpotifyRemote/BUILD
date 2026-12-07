load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

swift_library(
    name = "AyuSpotifyRemote",
    module_name = "AyuSpotifyRemote",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//Swiftgram/AyuSpotify:AyuSpotify",
        "//third-party/spotify:SpotifyiOS",
    ],
    visibility = [
        "//visibility:public",
    ],
)
