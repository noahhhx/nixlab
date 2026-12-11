#!/usr/bin/env bash
# Fail if a credential or a private homelab fact is in git. See docs/secrets.md.
#
#   ./scripts/check-secrets.sh           scan every commit, the index, and the work tree
#   ./scripts/check-secrets.sh --staged  scan only the index (the pre-commit hook)
#
# It runs two checks:
#   1. gitleaks with .gitleaks.toml: credentials, IP addresses, email
#      addresses, tailnet names, and credential file names.
#   2. Every file under secrets/ is a sops-encrypted YAML file.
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
	check_blobs < <(git ls-files --stage -- secrets | awk '{ print $2, $4 }')
else
	leaks
	leaks --staged
	leaks --pre-commit
	# Every version of every file that has ever been under secrets/, plus the work tree.
	check_blobs < <(git rev-list --all --objects -- secrets | awk 'NF == 2')
	check_blobs < <(git ls-files -- secrets | sed 's/^/worktree /')
fi

if [ "$failed" = 0 ]; then
	echo "check-secrets: no leaks ($MODE)"
fi
exit "$failed"
