#!/bin/bash
# What the official mongo image's entrypoint does that a deployment relies on,
# and nothing more:
#   - arguments starting with "-" are mongod's
#   - mongod listens on all interfaces unless told otherwise
#   - MONGO_INITDB_ROOT_USERNAME/PASSWORD create a root user on first start
#     (empty data directory) and turn on --auth from then on
set -euo pipefail

if [[ $# -eq 0 || $1 == -* ]]; then
	set -- mongod "$@"
fi
if [[ $1 != mongod ]]; then
	exec "$@"
fi

# has_arg NAME ARGS...: NAME appears, alone or as NAME=value
has_arg() {
	local name=$1 a
	shift
	for a; do
		[[ $a == "$name" || $a == "$name="* ]] && return 0
	done
	return 1
}

# arg_value NAME ARGS...: the value of NAME (either form), empty if absent
arg_value() {
	local name=$1
	shift
	while (($#)); do
		case $1 in
			"$name") echo "${2:-}"; return ;;
			"$name="*) echo "${1#*=}"; return ;;
		esac
		shift
	done
}

# a JavaScript string literal
js_str() {
	local s=$1
	s=${s//\\/\\\\}
	s=${s//\"/\\\"}
	s=${s//$'\n'/\\n}
	s=${s//$'\r'/\\r}
	s=${s//$'\t'/\\t}
	printf '"%s"' "$s"
}

user=${MONGO_INITDB_ROOT_USERNAME:-}
pass=${MONGO_INITDB_ROOT_PASSWORD:-}
if [[ -n $user || -n $pass ]] && [[ -z $user || -z $pass ]]; then
	echo >&2 "error: set both MONGO_INITDB_ROOT_USERNAME and MONGO_INITDB_ROOT_PASSWORD, or neither"
	exit 1
fi

shopt -s nullglob
initdb=(/docker-entrypoint-initdb.d/*.js /docker-entrypoint-initdb.d/*.sh)
shopt -u nullglob
dbpath=$(arg_value --dbpath "$@")
dbpath=${dbpath:-/data/db}

# First start: an empty data directory and something to set up. A private
# instance on localhost does the setup, without auth, then stops.
if [[ ! -e $dbpath/WiredTiger ]] && { [[ -n $user ]] || ((${#initdb[@]})); }; then
	echo "first start: initializing $dbpath"
	mongod --dbpath "$dbpath" --bind_ip 127.0.0.1 --port 27099 \
		--fork --logpath /tmp/mongod-init.log
	trap 'mongod --dbpath "$dbpath" --shutdown >/dev/null 2>&1 || true' EXIT

	if [[ -n $user ]]; then
		echo "creating root user '$user'"
		# on stdin, so the password never shows in a process list
		mongo --quiet --norc --port 27099 admin <<-EOJS
			db.createUser({
				user: $(js_str "$user"),
				pwd: $(js_str "$pass"),
				roles: [{ role: "root", db: "admin" }]
			})
		EOJS
	fi

	# as the official image: .js run against MONGO_INITDB_DATABASE (default
	# "test"), .sh are sourced; MONGO_PORT is the private instance's port
	export MONGO_PORT=27099
	for f in "${initdb[@]}"; do
		echo "running $f"
		case $f in
			*.js) mongo --quiet --norc --port 27099 "${MONGO_INITDB_DATABASE:-test}" "$f" ;;
			*.sh) . "$f" ;;
		esac
	done

	mongod --dbpath "$dbpath" --shutdown
	trap - EXIT
fi

if [[ -n $user ]]; then
	has_arg --auth "$@" || set -- "$@" --auth
fi

has_arg --bind_ip "$@" || has_arg --bind_ip_all "$@" || set -- "$@" --bind_ip_all

exec "$@"
