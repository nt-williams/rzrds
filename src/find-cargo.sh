#!/bin/sh
# Locate Cargo without requiring GUI-launched R sessions to inherit shell PATH.
if command -v cargo >/dev/null 2>&1; then
    command -v cargo
    exit 0
fi

for cargo_root in "${CARGO_HOME:-}" "${HOME:+$HOME/.cargo}" "${USERPROFILE:+$USERPROFILE/.cargo}"; do
    test -n "$cargo_root" || continue
    for cargo_name in cargo cargo.exe; do
        if test -x "$cargo_root/bin/$cargo_name"; then
            printf '%s\n' "$cargo_root/bin/$cargo_name"
            exit 0
        fi
    done
done

# Makevars reports the error only when compiling, so source builds can clean
# the package without having Rust installed.
exit 1
