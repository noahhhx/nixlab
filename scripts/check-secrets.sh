#!/usr/bin/env bash
# Fail if a credential or a private homelab fact is in git. See docs/secrets.md.
#
#   ./scripts/check-secrets.sh           scan every commit, the index, and the work tree
#   ./scripts/check-secrets.sh --staged  scan only the index (the pre-commit hook)
#
# It runs three checks:
#   1. gitleaks with .gitleaks.toml: credentials, IP addresses, email
#      addresses, tailnet names, and credential file names.
#   2. No gitleaks:allow marker silences a finding. Ask the owner first.
#   3. Every file under secrets/ is a sops-encrypted YAML file.
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v gitleaks >/dev/null; then
	exec nix shell nixpkgs#gitleaks --command "$0" "$@"
fi

MODE=all
case "${1:-}" in
"") ;;
--staged) MODE=staged ;;
*)
	echo "unknown argument: $1" >&2
	exit 2
	;;
esac

failed=0
fail() {
	echo "check-secrets: $*" >&2
	failed=1
}

leaks() {
	gitleaks git --config .gitleaks.toml --no-banner --redact --log-level warn "$@" . || fail "gitleaks found a leak (see above)"
}

# gitleaks skips any line that contains gitleaks:allow. Rescan those files
# with the marker removed. A mention of the marker in prose finds nothing.
# $1 is "staged" to read the index, or "worktree".
check_allow_markers() {
	local tmp file
	tmp=$(mktemp -d)
	while read -r file; do
		mkdir -p "$tmp/$(dirname "$file")"
		if [ "$1" = staged ]; then
			git show ":$file"
		else
			cat "$file"
		fi | sed 's/gitleaks:allow//g' >"$tmp/$file"
	done < <(if [ "$1" = staged ]; then git grep --cached -l 'gitleaks:allow'; else git grep -l 'gitleaks:allow'; fi || true)
	if [ -n "$(ls -A "$tmp")" ]; then
		gitleaks dir --config .gitleaks.toml --no-banner --redact --log-level warn "$tmp" ||
			fail "a gitleaks:allow marker hides the finding above. Move the value to sops or use a reserved example value; allow a line only with the owner's go-ahead"
	fi
	rm -rf "$tmp"
}

# A sops YAML file has a top-level sops block with a MAC, and every value
# above that block is ENC[...].
is_encrypted() {
	awk '
		/^sops:/ { in_sops = 1; next }
		in_sops && /^[^ ]/ { in_sops = 0 }
		in_sops && /mac: ENC\[/ { has_mac = 1 }
		in_sops { next }
		/^[[:space:]]*(#|$)/ { next }
		/:[[:space:]]+[^[:space:]|>]/ || /^[[:space:]]*-[[:space:]]+[^[:space:]]/ {
			if ($0 !~ /ENC\[/) plain = 1
		}
		END { exit !(has_mac && !plain) }
	'
}

# Reads "<git object> <path>" lines and checks each secrets/ file. The
# object "worktree" means the file on disk.
check_blobs() {
	local rev path
	while read -r rev path; do
		case "$path" in
		secrets/*.yaml) ;;
		secrets/*)
			fail "$path: only sops-encrypted .yaml files belong under secrets/"
			continue
			;;
		*) continue ;;
		esac
		if [ "$rev" = worktree ]; then
			[ -f "$path" ] || continue
			is_encrypted <"$path" || fail "$path: not sops-encrypted. Run: sops encrypt --in-place $path"
		else
			git cat-file blob "$rev" | is_encrypted || fail "$path ($rev): not sops-encrypted"
		fi
	done
}

if [ "$MODE" = staged ]; then
	leaks --staged
	check_allow_markers staged
	check_blobs < <(git ls-files --stage -- secrets | awk '{ print $2, $4 }')
else
	leaks
	leaks --staged
	leaks --pre-commit
	check_allow_markers worktree
	# Every version of every file that has ever been under secrets/, plus the work tree.
	check_blobs < <(git rev-list --all --objects -- secrets | awk 'NF == 2')
	check_blobs < <(git ls-files -- secrets | sed 's/^/worktree /')
fi

if [ "$failed" = 0 ]; then
	echo "check-secrets: no leaks ($MODE)"
fi
exit "$failed"
