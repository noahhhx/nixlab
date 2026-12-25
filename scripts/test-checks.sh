#!/usr/bin/env bash
# Proves that every repo check fires. Each case plants one violation in a
# scratch copy of the repo and expects the named check to fail with a message.
# Fixture values are built at run time so that this file holds no leak.
set -euo pipefail

cd "$(dirname "$0")/.."
REPO=$PWD
SYSTEM=$(nix eval --impure --raw --expr builtins.currentSystem)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

passed=0
failed=0

fresh() {
	rm -rf "$WORK/r"
	mkdir -p "$WORK/r"
	git -C "$REPO" ls-files -z | (cd "$REPO" && xargs -0 cp --parents -t "$WORK/r")
	git -C "$WORK/r" init -q
	git -C "$WORK/r" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m base
}

stage() { git -C "$WORK/r" add -A; }

lint_eval() { nix eval --raw "$WORK/r#checks.$SYSTEM.lint.drvPath"; }
vm_eval() { nix eval --raw "$WORK/r#checks.$SYSTEM.vm-test-server.drvPath"; }
host_eval() { nix eval --raw "$WORK/r#checks.$SYSTEM.toplevel-$1.drvPath"; }
lint_sh() { "$WORK/r/scripts/lint.sh"; }
scan() { (cd "$WORK/r" && ./scripts/check-secrets.sh --staged); }

# expect <fail|pass> <case name> <expected message> <command...>
expect() {
	local want=$1 name=$2 msg=$3 out rc
	shift 3
	stage
	set +e
	out=$("$@" 2>&1)
	rc=$?
	set -e
	if [ "$want" = fail ] && [ "$rc" != 0 ] && [[ "$out" == *"$msg"* ]]; then
		passed=$((passed + 1))
		echo "ok    $name"
	elif [ "$want" = pass ] && [ "$rc" = 0 ]; then
		passed=$((passed + 1))
		echo "ok    $name"
	else
		failed=$((failed + 1))
		echo "FAIL  $name (exit $rc, wanted $want with \"$msg\")"
		printf '%s\n' "$out" | tail -15 | sed 's/^/      /'
	fi
}

# The host from docs/add-a-host.md, or a minimal host if that page is gone,
# with its facts placeholder.
add_doc_host() {
	mkdir -p "$WORK/r/modules/hosts/_facts"
	if [ -f "$WORK/r/docs/add-a-host.md" ]; then
		awk '/^[[:space:]]*```nix/ { n++; inb = (n == 1); next } inb && /^[[:space:]]*```/ { exit } inb { sub(/^   /, ""); print }' \
			"$WORK/r/docs/add-a-host.md" >"$WORK/r/modules/hosts/mini1.nix"
	else
		cat >"$WORK/r/modules/hosts/mini1.nix" <<-'HOST'
			{
			  hosts.mini1.module = {
			    imports = [ ./_facts/mini1.nix ];
			    fileSystems."/" = {
			      device = "/dev/disk/by-label/root";
			      fsType = "ext4";
			    };
			    networking.hostName = "mini1";
			    nixpkgs.hostPlatform = "x86_64-linux";
			    system.stateVersion = "26.05";
			  };
			}
		HOST
	fi
	echo '{ }' >"$WORK/r/modules/hosts/_facts/mini1.nix"
}

drop_line() { grep -v -- "$2" "$WORK/r/$1" >"$WORK/tmp" && cat "$WORK/tmp" >"$WORK/r/$1"; }

echo "== hosts"
fresh
add_doc_host
expect pass "docs/add-a-host.md example passes lint" "" lint_eval
expect pass "docs/add-a-host.md example evaluates" "" host_eval mini1
expect pass "a host may import its own facts by path" "" lint_sh

fresh
add_doc_host
echo '{ boot.initrd.availableKernelModules = [ "nvme" ]; }' >"$WORK/r/modules/hosts/_facts/mini1.nix"
expect fail "hand-written hardware facts" "hand-written settings" lint_eval

fresh
add_doc_host
sed -i 's|networking.hostName = "mini1";|&\n    hardware.cpu.amd.updateMicrocode = true;|' "$WORK/r/modules/hosts/mini1.nix"
expect fail "hardware facts in the host file" "sets hardware facts" lint_eval

fresh
add_doc_host
drop_line modules/hosts/mini1.nix '_facts/mini1.nix'
expect fail "host without its facts import" "must import ./_facts/mini1.nix" lint_eval

fresh
add_doc_host
sed -i -e '1s|^{$|{ config, ... }:\n{|' -e 's|imports = \[|imports = [ config.flake.modules.nixos.server|' "$WORK/r/modules/hosts/mini1.nix"
expect fail "host that imports the server bundle again" "already adds it" lint_eval

fresh
add_doc_host
rm "$WORK/r/modules/hosts/_facts/mini1.nix"
expect fail "host without a facts file" "_facts/mini1.nix is missing" lint_eval

echo "== features"
fresh
printf '{\n  flake.modules.nixos.fail2ban = {\n    services.fail2ban.enable = true;\n  };\n}\n' >"$WORK/r/modules/networking/fail2ban.nix"
expect fail "feature without a page" "has no page" lint_eval

fresh
drop_line docs/features/tailscale.md 'trustedInterfaces'
expect fail "page omits an option the module sets" 'does not name `networking.firewall.trustedInterfaces`' lint_eval

fresh
sed -i 's/^| `services.tailscale.enable = true` |/| `services.tailscale.useRoutingFeatures = "both"` | x |\n&/' "$WORK/r/docs/features/tailscale.md"
expect fail "page lists an option the module does not set" 'lists `services.tailscale.useRoutingFeatures`' lint_eval

fresh
drop_line docs/features/ssh.md '^## Common tasks'
expect fail "page without a required heading" 'missing the heading "## Common tasks"' lint_eval

fresh
drop_line docs/features/README.md 'tailscale.md'
expect fail "page without a README row" "has no row for [tailscale.md]" lint_eval

fresh
echo "# Orphan" >"$WORK/r/docs/features/orphan.md"
expect fail "page without a module" "documents no module" lint_eval

fresh
drop_line docs/features/README.md 'hermes/hermes-brain.md'
expect fail "grouped page without a README row" "has no row for [hermes/hermes-brain.md]" lint_eval

fresh
echo "# Orphan" >"$WORK/r/docs/features/hermes/orphan.md"
expect fail "page without a module, in a group" "docs/features/hermes/orphan.md documents no module" lint_eval

fresh
cp "$WORK/r/docs/features/ssh.md" "$WORK/r/docs/features/hermes/ssh.md"
expect fail "the same page twice, at the top and in a group" "more than one page named ssh.md" lint_eval

fresh
mkdir -p "$WORK/r/docs/features/hermes/more"
cp "$WORK/r/docs/features/hermes/hermes.md" "$WORK/r/docs/features/hermes/more/hermes.md"
expect fail "page two directories down" "more than one directory below docs/features/" lint_eval

fresh
mv "$WORK/r/modules/networking/ssh.nix" "$WORK/r/modules/networking/openssh.nix"
expect fail "file not named after its feature" "Name the file ssh.nix" lint_eval

fresh
sed -i 's|^  flake.modules.nixos.ssh = {|  flake.modules.nixos.extra = { };\n&|' "$WORK/r/modules/networking/ssh.nix"
expect fail "two features in one file" "Put each feature in its own file" lint_eval

fresh
perl -0pi -e 's/\n  vmTests\.tailscale = .*?\x27\x27;\n//s' "$WORK/r/modules/networking/tailscale.nix"
expect fail "server feature without a VM test" "has no vmTests.tailscale" vm_eval

echo "== module structure"
fresh
sed -i 's|^{$|{ specialArgs = { }; }|' "$WORK/r/modules/systems.nix"
expect fail "specialArgs" "specialArgs is not used" lint_sh

fresh
sed -i 's|^  flake.modules.nixos.ssh = {|&\n    imports = [ ../core/base.nix ];|' "$WORK/r/modules/networking/ssh.nix"
expect fail "sibling import by path" "imports a .nix file by path" lint_sh

fresh
printf '\nSee [the guide](gone.md#steps).\n' >>"$WORK/r/docs/features/ssh.md"
expect fail "doc link to a missing file" "links to gone.md#steps" lint_sh

fresh
printf '\n```nix\nservices.foo = {\n```\n' >>"$WORK/r/docs/features/ssh.md"
expect fail "nix block in the docs that does not parse" "does not parse" lint_sh

echo "== secret scan"
octet=18
ip="198.$octet.42.17"
user=planted
dom=corp.io
ts=ts
v6=fd7a:115c
key=QYLPMN5HHHFPZAM2

fresh
expect pass "clean tree passes" "" scan

fresh
echo "address = \"192.0.2.10\"; owner = \"someone@example.com\";" >"$WORK/r/docs/example.txt"
expect pass "reserved example values pass" "" scan

for leak in "$ip" "$user@$dom" "mini1.tail1234.$ts.net" "$v6:a1e0:ab12:4843:cd96:6258:9e1b" "AKIA$key"; do
	fresh
	echo "value = \"$leak\";" >"$WORK/r/modules/leak.txt"
	expect fail "leak: ${leak:0:6}..." "leaks found" scan
done

fresh
echo "TOKEN=x" >"$WORK/r/.env"
expect fail "credential file name" "leaks found" scan

fresh
marker=gitleaks
marker+=:allow
echo "value = \"$ip\"; # $marker" >"$WORK/r/modules/leak.txt"
expect fail "gitleaks:allow hiding a finding" "marker hides" scan

fresh
mkdir -p "$WORK/r/secrets"
echo "api-token: hunter2" >"$WORK/r/secrets/app.yaml"
expect fail "plaintext file under secrets/" "not sops-encrypted" scan

echo
echo "test-checks: $passed passed, $failed failed"
[ "$failed" = 0 ]
