#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Run aurora-touchid-accounts against fake getent and fprintd-delete.
# Usage: test_touchid_accounts.sh path/to/aurora-touchid-accounts
set -eu

script=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/storage" "$work/state"

# The passwd database: $work/passwd stands in for /etc/passwd, $work/remote for
# SSSD, LDAP or systemd-homed. While that file is missing, the source does not
# answer, and getent exits with 2, as for a name that nobody knows. Looking up
# erin fails in another way.
cat >"$work/bin/getent" <<EOF
#!/bin/sh
if [ "\$1" = -s ]; then
	[ "\$*" = "-s files passwd" ] || exit 1
	cat "$work/passwd"
	exit
fi
[ "\$2" != erin ] || exit 1
cat "$work/passwd" "$work/remote" 2>/dev/null | grep "^\$2:" || exit 2
EOF
# Deleting dave's prints fails, as with the reader unavailable.
cat >"$work/bin/fprintd-delete" <<EOF
#!/bin/sh
echo "\$1" >>"$work/deleted"
[ "\$1" != dave ] || exit 1
rm -rf "$work/storage/\$1/apple-sep"
EOF
chmod +x "$work/bin/getent" "$work/bin/fprintd-delete"

account() {
	# account NAME [UID]: a stored print, and a record unless UID is "legacy".
	mkdir -p "$work/storage/$1/apple-sep/serial"
	echo print >"$work/storage/$1/apple-sep/serial/7"
	[ "$2" = legacy ] && return
	printf '[Account]\nUID=%s\nInstance=11111111-1111-4111-8111-111111111111\n\n[Prints]\napple-sep/serial/7=11111111-1111-4111-8111-111111111111\n' \
		"$2" >"$work/storage/$1/account"
}

passwd() {
	# passwd FILE NAME:UID...: write the accounts of a source.
	file=$work/$1
	shift
	for entry; do
		echo "${entry%:*}:x:${entry#*:}:${entry#*:}::/home/${entry%:*}:/bin/sh"
	done >"$file"
}

run() {
	# run STATUS: run the script and check its exit status.
	status=0
	: >"$work/deleted"
	PATH="$work/bin:$PATH" FPRINT_STORAGE="$work/storage" STATE_DIRECTORY="$work/state" \
		"$script" >"$work/out" 2>&1 || status=$?
	[ "$status" -eq "$1" ] || fail "exit status $status, expected $1"
	deleted=$(sort "$work/deleted" | tr '\n' ' ')
}

fail() { echo "FAIL: $*"; cat "$work/out"; exit 1; }

account alice 1001
account bob 1002
account carol 1004
account dave 1005
account frank legacy
account gina legacy
account hans 5001
account ida legacy

# The first run, at boot: hans's and ida's source does not answer.
passwd passwd alice:1001 bob:1002 carol:1004 dave:1005 frank:1006 gina:1008
run 0
[ -z "$deleted" ] || fail "deleted '$deleted' at boot"

# It answers later, and is away again at the next boot.
passwd remote hans:5001 ida:5002
run 0
[ -z "$deleted" ] || fail "deleted '$deleted' with every source there"
rm "$work/remote"
run 0
[ -z "$deleted" ] || fail "deleted '$deleted' with a source away again"

# An empty /etc/passwd removes nobody, and does not replace the list.
mv "$work/passwd" "$work/passwd.away"
: >"$work/passwd"
run 1
[ -z "$deleted" ] || fail "deleted '$deleted' without /etc/passwd"
mv "$work/passwd.away" "$work/passwd"

# bob, dave and gina are removed, carol is re-created with another uid. The
# source of hans and ida still does not answer. While a lookup fails, the list
# stays, and the next run finds the same accounts removed.
account erin 1007
passwd passwd alice:1001 carol:1014 frank:1006
run 1
[ "$deleted" = "bob carol dave gina " ] || fail "deleted '$deleted'"
grep -qx bob "$work/state/local-accounts" || fail "a failed lookup replaced the list"

# Live accounts, a failed lookup, a source that does not answer and adoptable prints are untouched.
for user in alice erin frank hans ida; do
	[ -f "$work/storage/$user/apple-sep/serial/7" ] || fail "$user lost a print"
done
grep -q '^UID=1001$' "$work/storage/alice/account" || fail "alice's record changed"
[ ! -e "$work/storage/frank/account" ] || fail "frank's prints got a record"

# Removed and re-created accounts lose their prints and records.
for user in bob carol gina; do
	[ ! -e "$work/storage/$user" ] || fail "$user's storage is still there"
done

# dave's prints could not be deleted: they stay, bound to nothing.
[ -f "$work/storage/dave/apple-sep/serial/7" ] || fail "dave's print vanished"
grep -q '^UID=$' "$work/storage/dave/account" || fail "dave's record kept a uid"
if grep -q '11111111-1111-4111-8111-111111111111' "$work/storage/dave/account"; then
	fail "dave's record kept its instance"
fi
[ "$(stat -c %a "$work/storage/dave/account")" = 600 ] || fail "dave's record is not 0600"

# dave left the list, and is still tried again.
rm -r "$work/storage/erin"
run 1
[ "$deleted" = "dave " ] || fail "deleted '$deleted' at the retry"
! grep -qx dave "$work/state/local-accounts" || fail "dave is still listed"
run 1
[ "$deleted" = "dave " ] || fail "deleted '$deleted' at the second retry"

# An account created while the script runs is on the list afterwards.
rm -r "$work/storage/dave"
account carol 1004
cat >"$work/bin/fprintd-delete" <<EOF
#!/bin/sh
echo "\$1" >>"$work/deleted"
rm -rf "$work/storage/\$1/apple-sep"
echo "judy:x:1009:1009::/home/judy:/bin/sh" >>"$work/passwd"
EOF
run 0
grep -qx judy "$work/state/local-accounts" || fail "judy is not listed"

echo "aurora-touchid-accounts: all checks passed"
