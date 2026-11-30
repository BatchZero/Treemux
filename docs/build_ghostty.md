# Rebuild GhosttyKit.xcframework

This note records how to rebuild the vendored `Treemux/Vendor/GhosttyKit.xcframework`
and the bundled Ghostty resources (`Treemux/ghostty/`, `Treemux/terminfo/`).

Treemux does not generate these artifacts in-repo. The xcframework is vendored
into source control (the `.a` slices go through Git LFS, see `.gitattributes`)
and updated manually whenever the embedded Ghostty runtime needs to change.

## Current Vendor State

| Item | Value |
|------|-------|
| Ghostty source | `1.4.0` release tarball (`https://release.files.ghostty.org/1.4.0/ghostty-1.4.0.tar.gz`) |
| Zig used | `0.17.0` (must match `minimum_zig_version` in Ghostty's `build.zig.zon`) |
| Xcode / SDK | Xcode 26.x, macOS SDK from Xcode (not Command Line Tools) |
| macOS slice | `arm64` only (`-Dxcframework-target=native`) |
| Headers | `include/ghostty.h` + `module.modulemap` from the same revision |

Previous upgrade: `1.3.1` → `1.4.0`.

## Why `native` And Not `universal`

Ghostty's build system can emit a universal xcframework (macOS `arm64 + x86_64`
plus iOS and iOS Simulator slices) with `-Dxcframework-target=universal`.
Treemux only ships Apple Silicon macOS builds (`scripts/build_macos_app.sh`
defaults to `RELEASE_ARCHS=arm64`), so a native build is used instead:

- It produces exactly the slice Treemux links, keeping the LFS object the same
  size as before.
- It compiles one target instead of four.

If Treemux ever needs an Intel slice, switch to `-Dxcframework-target=universal`
and verify the vendored library with `lipo -archs`.

## Prerequisites

- macOS with full Xcode installed and selected
  (`sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer`)
- Metal toolchain: `xcodebuild -downloadComponent MetalToolchain`
  (libghostty compiles its Metal shaders at build time)
- `gettext` (Homebrew: `brew install gettext`)
- The **exact** Zig version required by the Ghostty release being built.
  Check `minimum_zig_version` in `build.zig.zon` for the tag/tarball first, then
  download that version from <https://ziglang.org/download/>. Homebrew's `zig`
  is usually a newer patch release and is not what upstream CI tests against.

## Known Gotchas

### Zig's HTTP client and local proxies

`zig build` fetches every dependency listed in `build.zig.zon` over HTTPS.
Zig's built-in HTTP client does not work through a local HTTP proxy (it gets
`400 Bad Request` from Clash-style proxies on `127.0.0.1:7890`). Direct access
to `deps.files.ghostty.org` works, so run the build with the proxy variables
unset:

```bash
env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY zig build ...
```

### Do not pre-fetch dependencies with a bare `zig fetch`

Running `zig fetch <url>` by hand (without `--save`) stores the package under an
unnamed identity in the global cache (`~/.cache/zig/p/<hash>.tar.gz`). The
build's own dependency resolution then fails with a `hash mismatch` against the
manifest. If that happens, delete `~/.cache/zig/p/*.tar.gz` and the project's
`.zig-cache`, then let `zig build` fetch everything itself.

### Keep headers, library and resources in sync

The C API surface changes between Ghostty releases (runtime callback
signatures, struct layouts, enum values). Always replace the whole
xcframework, never just the `.a`. The shell-integration scripts and terminfo
under `zig-out/share/` must be synced into `Treemux/ghostty/` and
`Treemux/terminfo/` as well; they are pristine copies of upstream, not
Treemux-specific customizations.

## Build The XCFramework

```bash
BUILD=/tmp/ghostty-1.4.0-build
mkdir -p "$BUILD" && cd "$BUILD"

# Zig (version from build.zig.zon)
curl -sSLO https://ziglang.org/download/0.17.0/zig-aarch64-macos-0.17.0.tar.xz
mkdir zig && tar -xJf zig-aarch64-macos-0.17.0.tar.xz -C zig --strip-components=1

# Ghostty source (release tarball for the target version)
curl -sSLO https://release.files.ghostty.org/1.4.0/ghostty-1.4.0.tar.gz
tar -xzf ghostty-1.4.0.tar.gz
cd ghostty-1.4.0
grep minimum_zig_version build.zig.zon   # sanity check the Zig version

env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY \
  ../zig/zig build \
    -Doptimize=ReleaseFast \
    -Dapp-runtime=none \
    -Demit-xcframework=true \
    -Demit-macos-app=false \
    -Dxcframework-target=native \
    -Dversion-string=1.4.0
```

`-Dapp-runtime=none` builds libghostty as an embeddable library instead of a
standalone Ghostty app; `-Dversion-string` makes `ghostty_info()` report the
real version (upstream's release workflow sets it the same way).

Expected outputs:

```text
zig-out/macos/GhosttyKit.xcframework
zig-out/share/ghostty/shell-integration/**
zig-out/share/terminfo/**            (both the "ghostty" and "xterm-ghostty" names)
```

## Replace The Vendored Artifacts

From the Treemux repository root (inside a feature branch + worktree):

```bash
rm -rf Treemux/Vendor/GhosttyKit.xcframework
cp -R /tmp/ghostty-1.4.0-build/ghostty-1.4.0/zig-out/macos/GhosttyKit.xcframework \
      Treemux/Vendor/GhosttyKit.xcframework

SHARE=/tmp/ghostty-1.4.0-build/ghostty-1.4.0/zig-out/share
rsync -a --delete "$SHARE/ghostty/shell-integration/" Treemux/ghostty/shell-integration/
rsync -a --delete "$SHARE/terminfo/" Treemux/terminfo/
```

## Verify

```bash
# Single arm64 slice, advertised in the xcframework metadata
lipo -archs Treemux/Vendor/GhosttyKit.xcframework/*/libghostty.a
plutil -p Treemux/Vendor/GhosttyKit.xcframework/Info.plist

# Headers are byte-identical to the upstream revision
diff Treemux/Vendor/GhosttyKit.xcframework/*/Headers/ghostty.h \
     /tmp/ghostty-1.4.0-build/ghostty-1.4.0/include/ghostty.h

# LFS picked up the new static library
git lfs ls-files | grep libghostty
```

Then audit the C API diff between the old and new `ghostty.h` before building:

```bash
git diff <old-tag> <new-tag> -- include/ghostty.h
```

Pay particular attention to:

- `ghostty_runtime_config_s` callback signatures (`read_clipboard_cb`,
  `confirm_read_clipboard_cb`, `write_clipboard_cb`, `close_surface_cb`,
  `action_cb`) — these are implemented in `TreemuxGhosttyRuntime.swift`.
- Struct layouts that Treemux constructs directly
  (`ghostty_surface_config_s`, `ghostty_input_key_s`,
  `ghostty_env_var_s`, `ghostty_runtime_config_s`).
- `ghostty_clipboard_content_s`: since 1.4 `data` is length-delimited and is
  not NUL-terminated; never read it with `String(cString:)`.
- New enum cases in `ghostty_action_tag_e`, `ghostty_clipboard_request_e` and
  `ghostty_clipboard_e` (Swift switches with `default:` keep compiling, so
  grep for them explicitly).

Finally build Treemux and run the unit tests:

```bash
xcodebuild -project Treemux.xcodeproj -scheme Treemux -destination 'platform=macOS,arch=arm64' build
xcodebuild -project Treemux.xcodeproj -scheme Treemux -destination 'platform=macOS,arch=arm64' test
```

## Update Notes For Maintainers

When refreshing `GhosttyKit.xcframework`, record these details in the commit
or PR description, and update the table at the top of this file:

- Ghostty source version (tag or tarball URL)
- Zig version used
- Whether the macOS slice is `arm64` only or universal
- Whether the public headers changed, and which Swift call sites were adapted
- Whether `Treemux/ghostty/` and `Treemux/terminfo/` were re-synced
