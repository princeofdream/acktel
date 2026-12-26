#!/bin/bash
# Build acktel for AckShell (Linux/macOS)
# Pure Rust project — uses cargo, no CMake required
set -e

ARCH=""
BUILD_DIR=""
OUTPUT_DIR=""
TOOLCHAIN_ROOT=""
CLEAN=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -a|--arch) ARCH="$2"; shift 2 ;;
        -b|--build) BUILD_DIR="$2"; shift 2 ;;
        -o|--output) OUTPUT_DIR="$2"; shift 2 ;;
        -t|--toolchain) TOOLCHAIN_ROOT="$2"; shift 2 ;;
        -c|--clean) CLEAN=1; shift ;;
        -h|--help)
            echo "Usage: $0 -a <arch> [-t <toolchain_root>] [-o <output>] [-c]"
            echo ""
            echo "Arguments:"
            echo "  -a, --arch <arch>       Architecture: x86_64, aarch64, armv7"
            echo "  -t, --toolchain <path>  Rust target triple (e.g. aarch64-unknown-linux-gnu)"
            echo "  -o, --output <dir>      Install directory (binary copied to <dir>/bin/)"
            echo "  -c, --clean             Clean before build"
            echo "  -h, --help              Show help"
            echo ""
            echo "Dependencies:"
            echo "  - Rust toolchain (rustc + cargo)"
            echo "  - For cross-compilation: rustup target add <triple>"
            exit 0
            ;;
        x86_64|x86|aarch64|armv7) ARCH="$1"; shift ;;
        *) echo "Unknown: $1"; exit 1 ;;
    esac
done

ARCH="${ARCH:-x86_64}"

OS="$(uname -s)"
case "$OS" in
    Linux)  PLATFORM_OS="linux" ;;
    Darwin) PLATFORM_OS="macos" ;;
    *) echo "Unsupported: $OS"; exit 1 ;;
esac

if [[ "$PLATFORM_OS" == "macos" && "$ARCH" == "armv7" ]]; then
    echo "Error: armv7 is not supported on macOS"
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

MODULE_NAME="acktel"
DEFAULT_OUTPUT_DIR="$REPO_ROOT/output/target/$PLATFORM_OS/$ARCH"

OUTPUT_DIR="${OUTPUT_DIR:-$DEFAULT_OUTPUT_DIR}"

echo ""
echo "Building $MODULE_NAME ($PLATFORM_OS/$ARCH)"
echo ""

# ---------------------------------------------------------------------------
# Check Rust toolchain
# ---------------------------------------------------------------------------
RUSTC_BIN="$(command -v rustc || true)"
CARGO_BIN="$(command -v cargo || true)"

# Prefer the rustup-managed toolchain when one is available. On systems that
# have both rustup and a standalone compiler (e.g. Homebrew rustc on macOS),
# PATH may resolve to the standalone compiler, while `rustup target add`
# installs target standard libraries only into the rustup toolchain.
if command -v rustup &> /dev/null; then
    RUSTUP_RUSTC="$(rustup which rustc 2>/dev/null || true)"
    RUSTUP_CARGO="$(rustup which cargo 2>/dev/null || true)"
    if [[ -n "$RUSTUP_RUSTC" && -n "$RUSTUP_CARGO" && -x "$RUSTUP_RUSTC" && -x "$RUSTUP_CARGO" ]]; then
        RUSTC_BIN="$RUSTUP_RUSTC"
        CARGO_BIN="$RUSTUP_CARGO"
    fi
fi

if [[ -z "$RUSTC_BIN" || -z "$CARGO_BIN" || ! -x "$RUSTC_BIN" || ! -x "$CARGO_BIN" ]]; then
    echo "Error: rustc/cargo not found. Install Rust: https://rustup.rs"
    exit 1
fi

# Make sure cargo and its child processes use the same compiler that we probe
# below (important when PATH rustc/cargo are not the rustup-managed ones).
export RUSTC="$RUSTC_BIN"
export PATH="$(dirname "$RUSTC_BIN"):$PATH"

echo "rustc : $("$RUSTC_BIN" --version)"
echo "cargo : $("$CARGO_BIN" --version)"
echo ""

# ---------------------------------------------------------------------------
# Determine Rust target triple
# ---------------------------------------------------------------------------
NATIVE_ARCH="$(uname -m)"
NATIVE_ARCH="${NATIVE_ARCH/x86_64/x86_64}"
NATIVE_ARCH="${NATIVE_ARCH/aarch64/aarch64}"
NATIVE_ARCH="${NATIVE_ARCH/arm64/aarch64}"

TARGET_TRIPLE="${TOOLCHAIN_ROOT:-}"
if [[ -z "$TARGET_TRIPLE" ]]; then
    case "$PLATFORM_OS" in
        linux)
            case "$ARCH" in
                x86_64)  TARGET_TRIPLE="x86_64-unknown-linux-gnu" ;;
                aarch64) TARGET_TRIPLE="aarch64-unknown-linux-gnu" ;;
                armv7)   TARGET_TRIPLE="armv7-unknown-linux-gnueabihf" ;;
                *)       echo "Error: unsupported arch $ARCH for Linux"; exit 1 ;;
            esac
            ;;
        macos)
            case "$ARCH" in
                x86_64)  TARGET_TRIPLE="x86_64-apple-darwin" ;;
                aarch64) TARGET_TRIPLE="aarch64-apple-darwin" ;;
                *)       echo "Error: unsupported arch $ARCH for macOS"; exit 1 ;;
            esac
            ;;
    esac
fi

IS_CROSS=0
if [[ "$ARCH" != "$NATIVE_ARCH" ]]; then
    IS_CROSS=1
fi

CARGO_ARGS=("--manifest-path" "$SCRIPT_DIR/Cargo.toml" "--release")

if [[ $IS_CROSS -eq 1 ]]; then
    echo "Cross-compiling: $NATIVE_ARCH -> $ARCH ($TARGET_TRIPLE)"
    TARGET_LIBDIR="$("$RUSTC_BIN" --print target-libdir --target "$TARGET_TRIPLE" 2>/dev/null || true)"
    target_std_installed() {
        [[ -n "$TARGET_LIBDIR" && -d "$TARGET_LIBDIR" ]] && compgen -G "$TARGET_LIBDIR/libstd-*" > /dev/null
    }
    if ! target_std_installed; then
        if [[ -n "${RUSTUP_RUSTC:-}" && "$RUSTC_BIN" == "$RUSTUP_RUSTC" ]] && command -v rustup &> /dev/null; then
            echo "Installing Rust target: $TARGET_TRIPLE"
            rustup target add "$TARGET_TRIPLE"
            TARGET_LIBDIR="$("$RUSTC_BIN" --print target-libdir --target "$TARGET_TRIPLE" 2>/dev/null || true)"
        fi
    fi
    if ! target_std_installed; then
        echo "Error: Rust standard library for target $TARGET_TRIPLE is not installed."
        echo "  Compiler: $RUSTC_BIN"
        echo "  Install it with: rustup target add $TARGET_TRIPLE"
        echo "  If rustc/cargo come from a standalone toolchain rather than rustup,"
        echo "  install its $TARGET_TRIPLE target or put the rustup toolchain first in PATH."
        exit 1
    fi
    CARGO_ARGS+=("--target" "$TARGET_TRIPLE")
else
    echo "Compiling native: $ARCH"
fi

# ---------------------------------------------------------------------------
# Clean
# ---------------------------------------------------------------------------
if [[ "$CLEAN" == "1" ]]; then
    echo "Cleaning..."
    "$CARGO_BIN" clean --manifest-path "$SCRIPT_DIR/Cargo.toml"
fi

# ---------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------
echo ""
echo "Building release binary..."

"$CARGO_BIN" build "${CARGO_ARGS[@]}"

# ---------------------------------------------------------------------------
# Install binary + library
# ---------------------------------------------------------------------------
echo ""
echo "Installing to $OUTPUT_DIR/bin/"

if [[ $IS_CROSS -eq 1 ]]; then
    SRC_BINARY="$SCRIPT_DIR/target/$TARGET_TRIPLE/release/acktel"
    SRC_LIB="$SCRIPT_DIR/target/$TARGET_TRIPLE/release/libacktel.rlib"
else
    SRC_BINARY="$SCRIPT_DIR/target/release/acktel"
    SRC_LIB="$SCRIPT_DIR/target/release/libacktel.rlib"
fi

mkdir -p "$OUTPUT_DIR/bin"
cp "$SRC_BINARY" "$OUTPUT_DIR/bin/acktel"
echo "  -> $OUTPUT_DIR/bin/acktel"

# Copy library for nshell integration
mkdir -p "$OUTPUT_DIR/lib"
cp "$SRC_LIB" "$OUTPUT_DIR/lib/libacktel.rlib"
echo "  -> $OUTPUT_DIR/lib/libacktel.rlib"

echo ""
echo "Done!"
