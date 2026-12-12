#!/usr/bin/env bash
# Tiered verification for this flake.
#
#   ./scripts/verify.sh              secrets + lint + fmt + eval (the default)
#   ./scripts/verify.sh all          the default + selftest + build + vm
#   ./scripts/verify.sh <tier>...    any of: secrets lint fmt eval selftest build vm
#   ./scripts/verify.sh --fix fmt    apply formatting instead of checking it
#
# Tiers:
#   secrets  no credential or private fact is in git (scripts/check-secrets.sh)
#   lint     text rules: no specialArgs, no path imports, doc links resolve,
#            doc nix blocks parse
#   fmt      every tracked .nix file is formatted with nixfmt
#   eval     the whole flake evaluates (nix flake check --no-build, after
#            building import-from-derivation paths), including
#            the repo rules in modules/lint.nix
#   selftest every check above fires on a planted violation (scripts/test-checks.sh)
#   build    every host's system closure and deploy-rs activation builds
#   vm       every vm-test-* check boots its machine in QEMU and passes
set -euo pipefail

cd "$(dirname "$0")/.."

export NIX_CONFIG=$'experimental-features = nix-command flakes\nsystem-features = kvm nixos-test big-parallel benchmark'

FIX=0
TIERS=()
while [ $# -gt 0 ]; do
	case "$1" in
	--fix) FIX=1 ;;
	all) TIERS+=(secrets lint fmt eval selftest build vm) ;;
	secrets | lint | fmt | eval | selftest | build | vm) TIERS+=("$1") ;;
	*)
		echo "unknown argument: $1" >&2
		exit 2
		;;
	esac
	shift
done
[ "${#TIERS[@]}" -gt 0 ] || TIERS=(secrets lint fmt eval)

SYSTEM=$(nix eval --impure --raw --expr builtins.currentSystem)

say() { printf '\n==> %s\n' "$*"; }

# nix sees only files that git tracks.
untracked=$(git ls-files --others --exclude-standard -- '*.nix')
if [ -n "$untracked" ]; then
	echo "untracked .nix files, which nix ignores. Run git add -A first:" >&2
	echo "$untracked" >&2
	exit 1
fi

checks_matching() {
	nix eval --raw ".#checks.$SYSTEM" --apply "c: builtins.concatStringsSep \" \" (builtins.filter (n: builtins.match \"$1\" n != null) (builtins.attrNames c))"
}

build_checks() {
	local names
	names=$(checks_matching "$1")
	if [ -z "$names" ]; then
		echo "no checks match $1"
		return
	fi
	for n in $names; do
		say "building checks.$SYSTEM.$n"
		nix build -L --no-link ".#checks.$SYSTEM.$n"
	done
}

for tier in "${TIERS[@]}"; do
	case "$tier" in
	secrets)
		say secrets
		./scripts/check-secrets.sh
		;;
	lint)
		say lint
		./scripts/lint.sh
		;;
	selftest)
		say selftest
		./scripts/test-checks.sh
		;;
	fmt)
		say fmt
		mapfile -t files < <(git ls-files '*.nix')
		if [ "$FIX" = 1 ]; then
			nix fmt -- "${files[@]}"
		else
			nix fmt -- --check "${files[@]}"
		fi
		;;
	eval)
		say eval
		# The hermes package reads its uv.lock from a built source path (import
		# from derivation), which --no-build refuses to build. Evaluating every
		# check's drvPath builds those paths first, on a clean store too.
		nix eval --raw ".#checks.$SYSTEM" --apply 'cs: builtins.concatStringsSep "\n" (map (n: cs.${n}.drvPath) (builtins.attrNames cs))' >/dev/null
		nix flake check --no-build
		;;
	build)
		say build
		build_checks 'toplevel-.*|deploy-.*'
		;;
	vm)
		say vm
		build_checks 'vm-test-.*'
		;;
	esac
done

say "passed: ${TIERS[*]}"
