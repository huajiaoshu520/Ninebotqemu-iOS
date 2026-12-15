# GLib for the local iOS QEMU target

Run `bash rebuild.sh` in this directory on macOS to obtain or reuse the three checksum-pinned upstream tar archives, build PCRE2 and the GLib subset for ARM64 iOS Simulator and iOS, and verify both links. The build uses Xcode, Python 3, Meson, Ninja, pkg-config and CMake. The destination is `../deps/sim` or `../deps/dev`. Meson and CMake cache absolute paths. For a different working directory extract the source archive into a fresh directory.

The GLib configuration includes GLib and GModule only. It omits GObject, GIO and their build-time dependencies. GLib uses the upstream proxy-libintl fallback and PCRE2 with JIT disabled. The Meson script omits detection of pipe2 so that GLib uses its portable pipe and fcntl implementation on targets preceding iOS 27.

Use `PKG_CONFIG_LIBDIR="$PWD/../deps/sim/lib/pkgconfig" pkg-config --cflags --libs --static glib-2.0 gmodule-2.0` to print simulator flags. Replace sim with dev for a device build. Link the system libiconv.

With an ARM64 iOS simulator running, `xcrun simctl spawn booted "$PWD/verify-sim"` checks GLib strings, hash tables, regex matching and module support. The device test executable is a link check only. The test does not emulate a dashboard or install an application.
