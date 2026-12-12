#!/usr/bin/env bash
# Repo rules that a text search can check. modules/lint.nix checks the rest.
# scripts/test-checks.sh proves that each rule fires.
set -euo pipefail

cd "$(dirname "$0")/.."

failed=0
fail() {
	echo "lint: $*" >&2
	failed=1
}

# specialArgs hides module dependencies. Share a value with a let binding or
# a flake-parts option.
if hits=$(git grep -nE '\b(extraS|s)pecialArgs\b' -- '*.nix'); then
	fail "specialArgs is not used in this repo. Share the value with a let binding or a flake-parts option:"$'\n'"$hits"
fi

# A module never imports a sibling by path. It references
# config.flake.modules.nixos.<name>. A host file may import only its own facts.
# A path literal is unquoted, so it follows a space, [, (, or =.
path_import='(^|[[:space:]=(]|\[)\.\.?/[[:alnum:]._/+-]+\.nix'
while IFS=: read -r file line text; do
	host=$(basename "$file" .nix)
	if [[ "$file" == modules/hosts/* ]]; then
		stripped=${text//.\/_facts\/${host}.nix/}
		[[ "$stripped" =~ $path_import ]] || continue
	fi
	fail "$file:$line imports a .nix file by path. Reference config.flake.modules.nixos.<name> instead: $text"
done < <(git grep -nE "$path_import" -- 'modules/*.nix' 'modules/**/*.nix' || true)

# Every relative link in the docs points at a tracked file.
while read -r md; do
	dir=$(dirname "$md")
	while read -r target; do
		path=${target%%#*}
		[ -n "$path" ] || continue
		[ -e "$dir/$path" ] && git ls-files --error-unmatch "$dir/$path" >/dev/null 2>&1 && continue
		[ -d "$dir/$path" ] && continue
		fail "$md links to $target, which does not exist."
	done < <(grep -oE '\]\([^)[:space:]]+\)' "$md" | sed -E 's/^\]\((.*)\)$/\1/' | grep -vE '^[a-z]+:' || true)
done < <(git ls-files '*.md')

# Every nix block in the docs parses.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
while read -r md; do
	awk -v dir="$tmp" -v md="$md" '
		/^[[:space:]]*```nix[[:space:]]*$/ { n++; f = sprintf("%s/%s.%d.nix", dir, gensub(/\//, "_", "g", md), n); inb = 1; next }
		inb && /^[[:space:]]*```[[:space:]]*$/ { inb = 0; next }
		inb { print > f }
	' "$md"
done < <(git ls-files '*.md')
for f in "$tmp"/*.nix; do
	[ -e "$f" ] || continue
	# A snippet may be a bare attribute assignment, so also try it inside { }.
	# "with { };" lets a snippet name free variables such as config.
	{ echo 'with { };'; cat "$f"; } >"$f.expr"
	{ echo 'with { }; {'; cat "$f"; echo '}'; } >"$f.attrs"
	if ! nix-instantiate --parse "$f.expr" >/dev/null 2>&1 && ! nix-instantiate --parse "$f.attrs" >/dev/null 2>&1; then
		name=$(basename "$f")
		fail "a nix block in ${name%.*.nix} does not parse:"$'\n'"$(nix-instantiate --parse "$f.expr" 2>&1 | head -5)"
	fi
done

if [ "$failed" = 0 ]; then
	echo "lint: ok"
fi
exit "$failed"
