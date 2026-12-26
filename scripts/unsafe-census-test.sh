#!/usr/bin/env bash
# Copyright (c) Meta Platforms, Inc. and affiliates.
# All rights reserved.
#
# This source code is licensed under the BSD-style license found in the
# LICENSE file in the root directory of this source tree.

#
# End-to-end twins for scripts/unsafe-census.rs, run through its command line:
#   1 the real tree passes against the checked-in baseline, counting N>0 files
#   2 a scratch repository passes after write --init (its unsafe sits in the
#     package's unsafe module, src/unsafe.rs, where a raise may be justified)
#   3 a planted production unsafe block refuses (rc 1)
#   4 write refuses to raise without --justify (rc 2), writes with it, and
#     check against the committed base passes with the justify line
#   5 a committed hand raise of the baseline without a justify line refuses
#     against the base (rc 1), given as a revision and as --base auto, though
#     check alone passes
#   6 an unlocked decrease refuses (rc 1) until write locks it in
#   7 a new allow(unsafe_code) refuses (rc 1)
#   9 an unsafe block brought in by an expression include! inside a function
#     refuses (rc 1)
#  10 an out-of-line module inside a macro call (here a pass-through macro)
#     refuses (rc 2)
#  11 an include! in a macro_rules! body refuses (rc 2)
#  12 a module declared in an included file is followed beside that file, and
#     its unsafe block refuses as a production rise (rc 1)
#  13 a macro_rules! body that wraps its input in an inline module refuses
#     (rc 2)
#  14 a package's production unsafe outside its unsafe module is a ceiling:
#     a site moves between its files with no justify line; a rise refuses
#     (rc 1) and write refuses it with or without --justify (rc 2); the same
#     site in src/unsafe.rs is a justified raise there
#  15 a self-raised package ceiling: a canonical baseline generated for a
#     tree with new unsafe outside the unsafe module passes check alone and
#     refuses against the base baseline (rc 1)
#  16 a production path dependency in a workspace-excluded directory, which
#     Cargo builds and no census counts (rc 2)
#   8 a missing baseline, an unknown argument and an empty tree fail closed (rc 2)
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CENSUS="$SCRIPT_DIR/unsafe-census.rs"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

run() {
    last_out="$(rust-script "$CENSUS" "$@" 2>&1)"
    last_rc=$?
}

expect() {
    # expect <rc> <twin> [<text the output must contain>]
    if [ "$last_rc" -ne "$1" ]; then
        echo "$last_out" >&2
        fail "twin $2: rc $last_rc, want $1"
    fi
    if [ $# -ge 3 ]; then
        case "$last_out" in
            *"$3"*) ;;
            *) echo "$last_out" >&2; fail "twin $2: output lacks: $3" ;;
        esac
    fi
    echo "twin $2: ok (rc $last_rc)"
}

counted_files() {
    printf '%s\n' "$last_out" | sed -n 's/.* \([0-9][0-9]*\) Rust files counted.*/\1/p'
}

# 1: the real tree.
run --root "$ROOT" check
expect 0 1-real-tree "PASS: the census matches"
n="$(counted_files)"
if [ -z "$n" ] || [ "$n" -le 0 ]; then
    fail "twin 1: counted ${n:-no} files"
fi
echo "twin 1: $n Rust files counted"

SCRATCH=
rc=
for sig in 1 2 3 13 15; do eval "trap 'exit $((sig + 128))' $sig"; done
trap 'rc=$?; set +e; if [ -n "$SCRATCH" ]; then rm -rf "$SCRATCH"; fi; exit $rc' EXIT
SCRATCH="$(mktemp -d)" || exit 1
R="$SCRATCH/repo"
mkdir -p "$R/p/src" "$R/scripts" || exit 1
printf '[package]\nname = "p"\nversion = "0.1.0"\n' > "$R/p/Cargo.toml"
printf 'mod r#unsafe;\n' > "$R/p/src/lib.rs"
printf 'fn f() { unsafe {} }\nfn g() { unsafe {} }\n' > "$R/p/src/unsafe.rs"
: > "$R/scripts/unsafe-scope.toml"
g() { git -C "$R" -c user.name=census -c user.email=census@localhost "$@"; }
g init -q || exit 1

# 2: write --init, then check.
run --root "$R" write --init
expect 0 2-init
run --root "$R" check
expect 0 2-check "2 production unsafe tokens in 1 files"
g add -A && g commit -q -m base || exit 1

# 3: a planted block refuses.
printf 'fn f() { unsafe {} }\nfn g() { unsafe {} }\nfn h() { unsafe {} }\n' > "$R/p/src/unsafe.rs"
run --root "$R" check
expect 1 3-planted "rose from 2 to 3"

# 4: write needs --justify; with it, the base comparison passes.
run --root "$R" write
expect 2 4-no-justify "without --justify"
run --root "$R" write --justify "p/src/unsafe.rs=a third block for the test"
expect 0 4-justified
run --root "$R" check --base HEAD
expect 0 4-justified-against-base "BASE: compared against HEAD"

# 5: a committed hand raise without a justify line refuses against the base.
g add -A && g commit -q -m justified || exit 1
printf 'fn f() { unsafe {} }\nfn g() { unsafe {} }\nfn h() { unsafe {} }\nfn i() { unsafe {} }\n' > "$R/p/src/unsafe.rs"
sed -i -e 's/^total 3$/total 4/' -e 's|^p/src/unsafe.rs 3$|p/src/unsafe.rs 4|' -e '/^justify /d' "$R/scripts/unsafe-baseline.txt"
g add -A && g commit -q -m hand-raise || exit 1
run --root "$R" check
expect 0 5-hand-raise-alone
run --root "$R" check --base HEAD~1
expect 1 5-hand-raise-against-base "without a justify line"
# The same through --base auto: the merge-base with origin/<landing branch>.
g update-ref refs/remotes/origin/census-landing HEAD~1 || exit 1
REVERIE_LANDING_BRANCH=census-landing run --root "$R" check --base auto
expect 1 5-hand-raise-against-merge-base "(merge-base with origin/census-landing)"

# 6: a decrease refuses until written.
printf 'fn f() { unsafe {} }\n' > "$R/p/src/unsafe.rs"
run --root "$R" check
expect 1 6-unlocked-decrease "fell from 4 to 1"
run --root "$R" write
expect 0 6-lock-in
run --root "$R" check
expect 0 6-locked

# 7: a new allow(unsafe_code) refuses.
printf '#[allow(unsafe_code)]\nmod m {}\nmod r#unsafe;\n' > "$R/p/src/lib.rs"
run --root "$R" check
expect 1 7-new-allow "allow(unsafe_code) attributes outside tests rose from 0 to 1"

# 9: an unsafe block brought in by an expression include! inside a function
#    (the first version's review probe) refuses.
printf 'fn f() { unsafe {} }\npub fn probe() -> u8 {\n    include!("probe_expr.rs")\n}\n' > "$R/p/src/lib.rs"
printf 'unsafe { *(&7u8 as *const u8) }\n' > "$R/p/src/probe_expr.rs"
run --root "$R" check
expect 1 9-include-in-a-function "p/src/probe_expr.rs: production unsafe tokens rose from 0 to 1"
rm -f "$R/p/src/probe_expr.rs"

# 10: a module behind a pass-through macro (the second version's review
#     probe) refuses: a macro call may place its input anywhere. The `$`
#     below is macro_rules! syntax, written literally.
# shellcheck disable=SC2016
printf 'fn f() { unsafe {} }\nmacro_rules! p { ($($t:tt)*) => { $($t)* } }\np! { mod hidden; }\n' > "$R/p/src/lib.rs"
printf 'pub fn h() { unsafe {} }\n' > "$R/p/src/hidden.rs"
run --root "$R" check
expect 2 10-pass-through-module "a macro call declares an out-of-line module"
rm -f "$R/p/src/hidden.rs"

# 11: an include! in a macro_rules! body (the fourth version's N1) refuses:
#     rustc resolves it against each caller's file.
printf 'fn f() { unsafe {} }\nmacro_rules! inc { () => { include!("items.rs"); } }\ninc!();\n' > "$R/p/src/lib.rs"
printf 'pub fn i() { unsafe {} }\n' > "$R/p/src/items.rs"
run --root "$R" check
expect 2 11-include-in-macro-rules "a macro_rules! body calls include!"
rm -f "$R/p/src/items.rs"

# 12: a module declared in an included file (N3) is beside that file, as
#     rustc places it, so its unsafe block is a production rise.
mkdir -p "$R/p/src/inc" || exit 1
printf 'fn f() { unsafe {} }\ninclude!("inc/items.rs");\n' > "$R/p/src/lib.rs"
printf 'pub mod helper;\n' > "$R/p/src/inc/items.rs"
printf 'pub fn h() { unsafe {} }\n' > "$R/p/src/inc/helper.rs"
run --root "$R" check
expect 1 12-module-in-an-included-file "p/src/inc/helper.rs: production unsafe tokens rose from 0 to 1"
rm -f "$R/p/src/inc/items.rs" "$R/p/src/inc/helper.rs"
rmdir "$R/p/src/inc"

# 13: a macro_rules! body that wraps its input in an inline module (N4)
#     refuses: rustc places the input's module under the wrapper. The `$` is
#     macro_rules! syntax, written literally.
mkdir -p "$R/p/src/gen" || exit 1
# shellcheck disable=SC2016
printf 'fn f() { unsafe {} }\nmacro_rules! wrap { ($($t:tt)*) => { pub mod gen { $($t)* } } }\nwrap! { pub mod hidden; }\n' > "$R/p/src/lib.rs"
printf 'pub fn h() { unsafe {} }\n' > "$R/p/src/gen/hidden.rs"
run --root "$R" check
expect 2 13-macro-wrapping-its-input "a macro_rules! body wraps its input in an inline module"
rm -f "$R/p/src/gen/hidden.rs"
rmdir "$R/p/src/gen"

# 14: a package's production unsafe outside its unsafe module is a ceiling,
#     in a second scratch repository.
R2="$SCRATCH/repo2"
mkdir -p "$R2/p/src" "$R2/scripts" || exit 1
printf '[package]\nname = "p"\nversion = "0.1.0"\n' > "$R2/p/Cargo.toml"
printf 'mod a;\nmod b;\nmod r#unsafe;\n' > "$R2/p/src/lib.rs"
printf 'fn f() { unsafe {} }\n' > "$R2/p/src/a.rs"
: > "$R2/p/src/b.rs"
: > "$R2/p/src/unsafe.rs"
: > "$R2/scripts/unsafe-scope.toml"
run --root "$R2" write --init
expect 0 14-init
# A site that moves between the package's files needs no justify line.
: > "$R2/p/src/a.rs"
printf 'fn f() { unsafe {} }\n' > "$R2/p/src/b.rs"
run --root "$R2" write
expect 0 14-move-within-the-package
# A rise refuses, and write refuses it with or without a justify line.
printf 'fn f() { unsafe {} }\nfn g() { unsafe {} }\n' > "$R2/p/src/b.rs"
run --root "$R2" check
expect 1 14-rise "p: the package's production unsafe tokens outside src/unsafe/ rose from 1 to 2"
run --root "$R2" write --justify "p/src/b.rs=a reason"
expect 2 14-no-justify-outside "no justify line applies"
run --root "$R2" write
expect 2 14-no-override "no justification raises this ceiling"
# The same new site in the unsafe module is a justified raise there.
printf 'fn f() { unsafe {} }\n' > "$R2/p/src/b.rs"
printf 'fn g() { unsafe {} }\n' > "$R2/p/src/unsafe.rs"
run --root "$R2" write --justify "p/src/unsafe.rs=a raw syscall"
expect 0 14-into-the-unsafe-module
run --root "$R2" check
expect 0 14-checked

# 15: the ratchet isn't one if a change can raise it for itself. Twin 5 hand
# raises a count inside the unsafe module; this is the package ceiling, with
# every line and total canonical, which is the counterexample review raised
# against checking a tree only against the baseline it carries.
cp "$R2/scripts/unsafe-baseline.txt" "$SCRATCH/base-baseline.txt"
printf 'fn f() { unsafe {} }\nfn g() { unsafe {} }\n' > "$R2/p/src/b.rs"
rm -f "$R2/scripts/unsafe-baseline.txt"
run --root "$R2" write --init
expect 0 15-raised-baseline
run --root "$R2" check
expect 0 15-exactness-alone-passes
run --root "$R2" check --base-file "$SCRATCH/base-baseline.txt"
expect 1 15-self-raise-against-base "raised from 1 to 2 over the base baseline"

# 16: a workspace exclude doesn't make a directory another repository's.
# Cargo refuses sub/q as a member and then builds it as a path dependency,
# cargo metadata --no-deps lists members only, and rustc's artifact for it
# belongs to no counted package, so the manifests have to refuse it.
R3="$SCRATCH/excluded"
mkdir -p "$R3/p/src" "$R3/sub/q/src" "$R3/scripts"
: > "$R3/scripts/unsafe-scope.toml"
printf '[workspace]\nmembers = ["p"]\nexclude = ["sub"]\n' > "$R3/Cargo.toml"
printf '[package]\nname = "p"\nversion = "0.1.0"\n[dependencies]\nq = { path = "../sub/q" }\n' > "$R3/p/Cargo.toml"
printf 'fn f() { unsafe {} }\n' > "$R3/p/src/lib.rs"
printf '[package]\nname = "q"\nversion = "0.1.0"\n[workspace]\n' > "$R3/sub/q/Cargo.toml"
printf 'fn f() { unsafe {} }\nfn g() { unsafe {} }\n' > "$R3/sub/q/src/lib.rs"
run --root "$R3" check
expect 2 16-excluded-path-dependency "neither a package the census counts nor under a declared external root"

# 8: fail closed.
run --root "$R" --baseline "$SCRATCH/missing.txt" check
expect 2 8-missing-baseline
run --root "$R" check --frobnicate
expect 2 8-unknown-argument
mkdir -p "$SCRATCH/empty/scripts" && : > "$SCRATCH/empty/scripts/unsafe-scope.toml"
run --root "$SCRATCH/empty" check
expect 2 8-empty-tree "no Rust files"

echo "unsafe-census twins: all passed"
