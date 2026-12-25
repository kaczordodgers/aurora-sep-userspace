#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Run aurora-touchid-accounts with the real getent, and with a source in
# nsswitch.conf that does not answer. /etc is replaced in a mount namespace,
# so this runs as root, or where unprivileged user namespaces are allowed.
# Usage: test_touchid_accounts_getent.sh path/to/aurora-touchid-accounts
set -eu

if [ "${1:-}" != --inside ]; then
	script=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
	work=$(mktemp -d)
	trap 'rm -rf "$work"' EXIT
	user=
	[ "$(id -u)" -eq 0 ] || user=--map-root-user
	# shellcheck disable=SC2086
	unshare $user --mount sh "$0" --inside "$script" "$work"
	exit
fi
script=$2
work=$3

fail() { echo "FAIL: $*"; exit 1; }

mkdir -p "$work/bin" "$work/state" "$work/storage/bob/apple-sep" "$work/storage/hans/apple-sep"
cat >"$work/bin/fprintd-delete" <<EOF
#!/bin/sh
echo "\$1" >>"$work/deleted"
rm -r "$work/storage/\$1/apple-sep"
EOF
chmod +x "$work/bin/fprintd-delete"
: >"$work/deleted"

# There is no libnss_away.so.2, so this source never answers.
echo "passwd: files away" >"$work/nsswitch.conf"
printf 'root:x:0:0::/root:/bin/sh\nbob:x:1002:1002::/home/bob:/bin/sh\n' >"$work/passwd"
mount --bind "$work/nsswitch.conf" /etc/nsswitch.conf
mount --bind "$work/passwd" /etc/passwd

run() {
	PATH="$work/bin:$PATH" FPRINT_STORAGE="$work/storage" STATE_DIRECTORY="$work/state" "$script" ||
		fail "exit status $?"
}

# What makes hans look like a removed account.
status=0
getent passwd hans || status=$?
[ "$status" -eq 2 ] || fail "getent exits with $status for a source that does not answer"

run
[ ! -s "$work/deleted" ] || fail "deleted '$(cat "$work/deleted")' while a source does not answer"

echo 'root:x:0:0::/root:/bin/sh' >"$work/passwd"
run
[ "$(cat "$work/deleted")" = bob ] || fail "deleted '$(cat "$work/deleted")', expected bob"

echo "aurora-touchid-accounts with the real getent: all checks passed"
