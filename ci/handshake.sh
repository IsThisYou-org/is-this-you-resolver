#! /bin/sh
# Live checks for the handshake profile (no TLS).
#
# Mode selection is COMPOSE_PROFILES=handshake, which is also the value
# in .env. The same selection is `docker compose --profile handshake`.
#
# The full node image is not on Docker Hub. CI builds it before this
# script runs. handshake-volume-resolver starts when the full node
# container is running, so BIND can answer ICANN names while hsd is
# still loading the chain. The full node health check stays. Handshake
# names are not queried: the chain is still synchronising. The front
# door is still checked for ICANN names, and the full node is checked
# for an RD=0 root NS answer.
#
# The stack must already be up. If a container has exited or is
# unhealthy, this prints `docker compose ps` and `docker compose logs`
# and exits at once.

set -eu

# Documented in README.md. Matches COMPOSE_PROFILES=handshake in .env.
export COMPOSE_PROFILES=handshake

DNS_HOST=${DNS_HOST:-127.0.0.1}
DNS_PORT=${DNS_PORT:-53}
NODE_IP=${NODE_IP:-172.30.53.10}
DOH_URL=${DOH_URL:-http://127.0.0.1:8080/dns/api/v1.0/resolv?name=com&type=SOA}
# Wall-clock bound for the root zone to load and answer com SOA.
WAIT_SECONDS=${WAIT_SECONDS:-240}
NODE_WAIT_SECONDS=${NODE_WAIT_SECONDS:-180}
DIG_TIME=${DIG_TIME:-5}

passed=0
failed=0
skipped=0

pass() {
	passed=$((passed + 1))
	printf 'PASS  %s\n' "$*"
}

fail() {
	failed=$((failed + 1))
	printf 'FAIL  %s\n' "$*"
}

need_cmd() {
	if ! command -v "$1" >/dev/null 2>&1
	then
		printf 'ERROR  required command not found: %s\n' "$1" >&2
		exit 2
	fi
}

dump_compose() {
	printf '\n--- docker compose ps ---\n' >&2
	docker compose ps -a >&2 || true
	printf '\n--- docker compose logs ---\n' >&2
	docker compose logs >&2 || true
}

fail_fast() {
	printf 'FAIL  %s\n' "$*" >&2
	dump_compose
	exit 1
}

# Exit at once when a container has stopped, is restarting, or is unhealthy.
require_container() {
	name=$1
	status=$(docker inspect -f '{{.State.Status}}' "${name}" 2>/dev/null) || fail_fast "${name} is not present"
	case "${status}" in
	running) ;;
	*) fail_fast "${name} has status ${status}" ;;
	esac
	health=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "${name}" 2>/dev/null) || health=
	if test "${health}" = "unhealthy"
	then
		fail_fast "${name} is unhealthy"
	fi
	restarts=$(docker inspect -f '{{.RestartCount}}' "${name}" 2>/dev/null) || restarts=0
	if test "${restarts}" -gt 0
	then
		fail_fast "${name} has exited (restart count ${restarts})"
	fi
}

require_stack() {
	if docker inspect is-this-you-icann-resolver >/dev/null 2>&1 \
		|| docker inspect handshake-full-node >/dev/null 2>&1 \
		|| docker inspect easy-nginx >/dev/null 2>&1
	then
		fail_fast "a service outside the handshake profile is present"
	fi
	require_container is-this-you-hsd-full-node
	require_container ethereum-dns-gateway
	require_container handshake-volume-resolver
	require_container json-doh-proxy
}

dig_query() {
	dig @"${DNS_HOST}" -p "${DNS_PORT}" \
		+time="${DIG_TIME}" +tries=1 \
		+rec +notcp +noadflag \
		+nocmd +nostats \
		"$@"
}

dig_header_status() {
	printf '%s\n' "$1" | awk '
		/status:/ {
			if (match($0, /status:[[:space:]]*[A-Z]+/)) {
				s = substr($0, RSTART, RLENGTH)
				sub(/status:[[:space:]]*/, "", s)
				print s
				exit
			}
		}
	'
}

dig_count_field() {
	label=$1
	text=$2
	printf '%s\n' "${text}" | awk -v lab="${label}" '
		{
			pat = lab ":[[:space:]]*[0-9]+"
			if (match($0, pat)) {
				s = substr($0, RSTART, RLENGTH)
				sub(/.*:[[:space:]]*/, "", s)
				print s
				exit
			}
		}
	'
}

section_has_type() {
	text=$1
	section=$2
	type=$3
	printf '%s\n' "${text}" | awk -v sec="${section}" -v typ="${type}" '
		BEGIN { insec = 0; found = 1 }
		$0 ~ (";; " sec " SECTION:") { insec = 1; next }
		/^;;/ { if (insec) insec = 0 }
		insec && $4 == typ { found = 0; exit }
		END { exit found }
	'
}

http_get() {
	# Prints the body, then a line "HTTP <code>". Empty on a transport error.
	url=$1
	raw=$(curl -sS --max-time 10 -w '\nHTTP %{http_code}\n' "${url}" 2>/dev/null) || {
		printf '\n'
		return 1
	}
	printf '%s\n' "${raw}"
}

doh_is_soa() {
	body=$1
	printf '%s\n' "${body}" | python3 -c '
import json, sys
raw = sys.stdin.read().strip()
try:
    doc = json.loads(raw)
except json.JSONDecodeError:
    sys.stderr.write("response is not JSON\n")
    sys.exit(1)
status = doc.get("Status")
answers = doc.get("Answer") or []
soa = [a for a in answers if a.get("typename") == "SOA" or a.get("type") == 6]
if status != 0 or not soa:
    sys.stderr.write("Status=%r answers=%d\n" % (status, len(answers)))
    sys.exit(1)
'
}

# Image dig, inside the full node. RD=0 is the default for -s.
node_dig() {
	docker exec is-this-you-hsd-full-node /usr/local/bin/dig -s 127.0.0.1 . NS 2>&1 || true
}

# Same query from another container on the resolver network, at the
# address HSD_MASTERS uses. The host dig is not used here: that address
# is on the Compose bridge.
node_dig_at() {
	network=$(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{end}}' is-this-you-hsd-full-node)
	docker run --rm --network "${network}" --entrypoint /usr/local/bin/dig \
		jamesstevens/is-this-you-hsd-full-node -s "${NODE_IP}" . NS 2>&1 || true
}

# ---------------------------------------------------------------------------
need_cmd dig
need_cmd curl
need_cmd awk
need_cmd python3
need_cmd docker

require_stack

# The volume resolver starts when the full node container is running.
# The full node health check remains on that service.
config_file=$(mktemp)
docker compose config --format json > "${config_file}"
if ! python3 - "${config_file}" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
dep = doc["services"]["handshake-volume-resolver"]["depends_on"]["is-this-you-hsd-full-node"]
cond = dep.get("condition")
if cond != "service_started":
    sys.stderr.write("handshake-volume-resolver full-node condition is %r\n" % (cond,))
    sys.exit(1)
health = doc["services"]["is-this-you-hsd-full-node"].get("healthcheck") or {}
if not health or health.get("disable"):
    sys.stderr.write("is-this-you-hsd-full-node healthcheck is missing\n")
    sys.exit(1)
PY
then
	rm -f "${config_file}"
	fail_fast "handshake-volume-resolver full-node start condition"
fi
rm -f "${config_file}"

printf 'Waiting up to %ss for the full node proxy to answer . NS\n' "${NODE_WAIT_SECONDS}"
start=$(date +%s)
deadline=$((start + NODE_WAIT_SECONDS))
node_ready=0
node_out=
while true
do
	now=$(date +%s)
	if test "${now}" -ge "${deadline}"
	then
		break
	fi
	require_stack
	node_out=$(node_dig)
	if printf '%s\n' "${node_out}" | grep -q NOERROR \
		&& printf '%s\n' "${node_out}" | grep -q aa
	then
		node_ready=1
		break
	fi
	sleep 2
done
if test "${node_ready}" != 1
then
	printf 'FAIL  full node . NS was not NOERROR with aa within %ss\n' "${NODE_WAIT_SECONDS}" >&2
	printf '%s\n' "${node_out}" | sed 's/^/  /' >&2
	dump_compose
	exit 1
fi
pass "full node RD=0 . NS is NOERROR with aa"

# The image dig prints "NOERROR" and "aa". It does not print an ISC status line.
bridge_out=$(node_dig_at)
if printf '%s\n' "${bridge_out}" | grep -q NOERROR \
	&& printf '%s\n' "${bridge_out}" | grep -q aa
then
	pass "RD=0 . NS at ${NODE_IP} is NOERROR with aa"
else
	fail "RD=0 . NS at ${NODE_IP} expected NOERROR with aa"
	printf '%s\n' "${bridge_out}" | sed 's/^/  /'
fi

printf 'Waiting up to %ss for rd=1 com SOA at %s:%s\n' "${WAIT_SECONDS}" "${DNS_HOST}" "${DNS_PORT}"
start=$(date +%s)
deadline=$((start + WAIT_SECONDS))
ready=0
next_report=${start}
while true
do
	now=$(date +%s)
	if test "${now}" -ge "${deadline}"
	then
		break
	fi
	require_stack
	out=$(dig_query +nodnssec com SOA 2>&1) || true
	st=$(dig_header_status "${out}")
	ans=$(dig_count_field ANSWER "${out}")
	if test "${st}" = "NOERROR" && test "${ans:-0}" -ge 1
	then
		ready=1
		break
	fi
	if test "${now}" -ge "${next_report}"
	then
		hint=$(printf '%s\n' "${out}" | awk '/communications error/ { sub(/^;; /, ""); print; exit }')
		if test -n "${hint}"
		then
			printf '  still waiting (%ss) status=%s (%s)\n' "$((now - start))" "${st:-none}" "${hint}"
		else
			printf '  still waiting (%ss) status=%s\n' "$((now - start))" "${st:-none}"
		fi
		next_report=$((now + 15))
	fi
	sleep 2
done

if test "${ready}" != 1
then
	printf 'FAIL  rd=1 com SOA was not NOERROR within %ss\n' "${WAIT_SECONDS}" >&2
	dump_compose
	exit 1
fi
waited=$(( $(date +%s) - start ))
pass "rd=1 com SOA is NOERROR (front end answered after ${waited}s)"

require_stack
out=$(dig_query +dnssec com SOA 2>&1) || true
st=$(dig_header_status "${out}")
if test "${st}" != "NOERROR"
then
	fail "rd=1 com SOA +dnssec expected NOERROR, got status=${st:-none}"
	printf '%s\n' "${out}" | sed 's/^/  /'
elif section_has_type "${out}" ANSWER RRSIG
then
	pass "rd=1 com SOA +dnssec has an RRSIG in the answer"
else
	fail "rd=1 com SOA +dnssec expected an RRSIG in the answer"
	printf '%s\n' "${out}" | sed 's/^/  /'
fi

# ci/icann.sh checks that a validating resolver returns SERVFAIL for a
# deliberately broken DNSSEC name. This front end returns NOERROR for
# those names, so that check stays on the icann profile.

# DNS-over-HTTPS through json-doh-proxy (host port 8080).
doh_deadline=$(( $(date +%s) + 30 ))
doh_ok=0
doh_body=
while true
do
	require_stack
	raw=$(http_get "${DOH_URL}" || true)
	code=$(printf '%s\n' "${raw}" | awk '/^HTTP / { c = $2 } END { print c }')
	doh_body=$(printf '%s\n' "${raw}" | sed '/^HTTP /d')
	if test "${code}" = "200" && doh_is_soa "${doh_body}"
	then
		doh_ok=1
		break
	fi
	now=$(date +%s)
	if test "${now}" -ge "${doh_deadline}"
	then
		break
	fi
	sleep 2
done
if test "${doh_ok}" = 1
then
	pass "DoH com SOA via json-doh-proxy is a NOERROR answer"
else
	fail "DoH com SOA via json-doh-proxy did not return a valid answer (HTTP ${code:-none})"
	printf '%s\n' "${doh_body}" | sed 's/^/  /'
fi

printf '\n%d passed, %d failed, %d skipped\n' "${passed}" "${failed}" "${skipped}"
if test "${failed}" -ne 0
then
	exit 1
fi
exit 0
