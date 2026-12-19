#!/usr/bin/env bash
# Runs the monitoring stack (deploy/monitoring, docs/monitoring.md) on this machine's Docker and checks it end to end.
# The TestDeploy target runs it, locally and in CI:
#
#   bash deploy/test/monitoring-tests.sh
#
# It uses the project passel-monitoring-test and port 3399 on 127.0.0.1, and removes both, volumes included, when it
# ends. It checks:
#
#   - Loki's and Alloy's configurations validate, and passel-monitoring refuses an env file that isn't filled in;
#   - Loki runs with retention on and 14 days of it, and publishes no port;
#   - Grafana provisioned the data source, the contact point and every alert rule, with its templates unescaped;
#   - Alloy ships a container of the project "passel", with the API's level as a label, and drops another project's;
#   - the largest client error report the API takes reaches Loki as one line, with its level, and parses;
#   - with passel-probe's lines and the API's lines in Loki, the 5xx, error and unhealthy rules go off, and the
#     silence rule does not; with a certificate line of 3 days left, the certificate rule goes off; ten client
#     errors from one client set off the spike rule for that client, and three from another don't.
#
# What it can't show: the journal (Alloy reads it on the server only), Telegram, and the tailnet.
set -euo pipefail

export MSYS_NO_PATHCONV=1

host_path() {
    if command -v cygpath >/dev/null; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo=$(cd -- "$here/../.." && pwd -P)
monitoring=$(host_path "$repo/deploy/monitoring")
wrapper=$repo/deploy/server/passel-monitoring

readonly PROJECT=passel-monitoring-test
readonly PORT=3399
readonly CURL_IMAGE=curlimages/curl:8.24.0@sha256:7e4453d5b75226300a567e6b7b865d8c0da503d1550bbf5cd57849d69c8d9d4c
readonly ALPINE_IMAGE=alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e
loki_image=$(sed -n 's/^ *image: \(grafana\/loki:.*\)$/\1/p' "$monitoring/compose.yaml")
alloy_image=$(sed -n 's/^ *image: \(grafana\/alloy:.*\)$/\1/p' "$monitoring/compose.yaml")

work=$(host_path "$(mktemp -d)")
password=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
run_id=$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')
containers=()

passed=0
failed=0

ok() {
    passed=$((passed + 1))
    echo "ok: $*"
}

not_ok() {
    failed=$((failed + 1))
    echo "FAIL: $*" >&2
}

# Passes when a jq filter holds for a JSON document
check_jq() {
    local name=$1 document=$2
    shift 2
    if jq -e "$@" <<<"$document" >/dev/null; then ok "$name"; else not_ok "$name"; fi
}

check() {
    local name=$1
    shift
    if "$@"; then ok "$name"; else not_ok "$name"; fi
}

monitoring() {
    PASSEL_MONITORING_ROOT=$monitoring PASSEL_MONITORING_ENV=$work/monitoring.env PASSEL_MONITORING_PROJECT=$PROJECT \
        PASSEL_GRAFANA_PORT=$PORT bash "$wrapper" "$@"
}

cleanup() {
    if [[ -n ${PASSEL_MONITORING_TESTS_KEEP:-} ]]; then
        echo "Kept the stack: project $PROJECT, admin password $password" >&2
        return
    fi
    if [[ $failed -gt 0 || ${1:-} == failed ]]; then
        monitoring logs >&2 || true
    fi
    if [[ ${#containers[@]} -gt 0 ]]; then
        docker rm --force "${containers[@]}" >/dev/null 2>&1 || true
    fi
    PASSEL_MONITORING_ENV=$work/monitoring.env PASSEL_GRAFANA_PORT=$PORT docker compose --project-name "$PROJECT" \
        --project-directory "$monitoring" --file "$monitoring/compose.yaml" down --volumes --remove-orphans \
        >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

grafana() {
    curl --silent --show-error --fail --max-time 20 --user "admin:$password" "http://127.0.0.1:$PORT$1" "${@:2}"
}

# A LogQL query through Grafana's data source proxy, over the last 15 minutes: the number of lines it matched
count_lines() {
    local now start
    now=$(date +%s)
    start=$((now - 900))
    grafana "/api/datasources/proxy/uid/loki/loki/api/v1/query_range" --get \
        --data-urlencode "query=$1" --data-urlencode "start=${start}000000000" \
        --data-urlencode "end=$((now + 60))000000000" --data-urlencode "limit=1000" |
        jq -r '[.data.result[].values | length] | add // 0' | tr -d '\r'
}

wait_for_lines() {
    local name=$1 query=$2 want=$3 got=0
    for _ in $(seq 1 30); do
        got=$(count_lines "$query")
        [[ $got -ge $want ]] && break
        sleep 2
    done
    if [[ $got -ge $want ]]; then ok "$name"; else not_ok "$name: $got lines, wanted $want"; fi
}

# The time in seconds on the clock the stack runs on, which Grafana evaluates by. On Docker Desktop that is a VM's
# clock, which can be apart from this machine's
stack_now() {
    docker run --rm "$ALPINE_IMAGE" date +%s | tr -d '\r'
}

# Pushes lines to Loki as passel-probe's journal lines, in one request, from inside the stack's internal network. Each
# argument is a line's time in nanoseconds, a space and the line
push_probe_lines() {
    local body
    body=$(printf '%s\n' "$@" | jq -R -s -c \
        '{streams: [{stream: {job: "journal", identifier: "passel-probe"},
            values: [split("\n")[] | select(. != "") | capture("^(?<at>[0-9]+) (?<line>.*)$") | [.at, .line]]}]}' |
        tr -d '\r')
    docker run --rm --network "${PROJECT}_logs" "$CURL_IMAGE" --silent --show-error --fail \
        --header 'Content-Type: application/json' --data "$body" http://loki:3100/loki/api/v1/push
}

# --- The configurations, without running anything ------------------------------------------------------------------

echo "--- the configurations"
mounted=$(host_path "$monitoring")
check "Loki's configuration validates" docker run --rm --volume "$mounted:/m:ro" "$loki_image" \
    -config.file=/m/loki.yaml -verify-config
check "Alloy's configuration validates" docker run --rm --volume "$mounted:/m:ro" "$alloy_image" \
    validate /m/config.alloy
check "Alloy's configuration is formatted" docker run --rm --volume "$mounted:/m:ro" "$alloy_image" \
    fmt --test /m/config.alloy

cp "$repo/deploy/server/monitoring.env.example" "$work/monitoring.env"
if monitoring up >"$work/out" 2>&1; then
    not_ok "passel-monitoring up refuses the unfilled example"
else
    grep -q "fill in GF_SECURITY_ADMIN_PASSWORD TELEGRAM_BOT_TOKEN TELEGRAM_CHAT_ID" "$work/out" &&
        ok "passel-monitoring up refuses the unfilled example" ||
        not_ok "passel-monitoring up says what to fill in: $(cat "$work/out")"
fi

# --- The stack ------------------------------------------------------------------------------------------------------

echo "--- starting the stack"
sed -i \
    -e "s|^GF_SECURITY_ADMIN_PASSWORD=.*|GF_SECURITY_ADMIN_PASSWORD=$password|" \
    -e 's|^TELEGRAM_BOT_TOKEN=.*|TELEGRAM_BOT_TOKEN=0:not-a-token|' \
    -e 's|^TELEGRAM_CHAT_ID=.*|TELEGRAM_CHAT_ID=-1001234567890|' \
    -e "s|^PASSEL_GRAFANA_PORT=.*|PASSEL_GRAFANA_PORT=$PORT|" \
    "$work/monitoring.env"
monitoring up || {
    not_ok "the stack starts"
    exit 1
}
ok "the stack starts"

for _ in $(seq 1 30); do
    grafana /api/datasources/uid/loki/health >/dev/null 2>&1 && break
    sleep 2
done
check_jq "Grafana reaches Loki" "$(grafana /api/datasources/uid/loki/health | tr -d '\r')" '.status == "OK"'

ports=$(docker ps --filter "label=com.docker.compose.project=$PROJECT" --format '{{.Names}} {{.Ports}}')
check "only Grafana publishes a port, on the loopback address" bash -c '
    grep -q "grafana-1 127.0.0.1:'"$PORT"'->3000/tcp" <<<"$1" &&
        ! grep -v "grafana-1" <<<"$1" | grep -q -- "->"' _ "$ports"

loki_config=$(grafana /api/datasources/proxy/uid/loki/config)
check "Loki's retention is on" grep -q "retention_enabled: true" <<<"$loki_config"
check "Loki keeps 14 days" grep -qE "^ *retention_period: (2w|14d|336h)$" <<<"$loki_config"

rules=$(grafana /api/v1/provisioning/alert-rules | tr -d '\r')
for uid in passel-api-unhealthy passel-probe-silent passel-http-5xx passel-api-errors passel-client-errors-spike \
    passel-disk-filling passel-certificate-expiring; do
    check_jq "the rule $uid is provisioned" "$rules" --arg uid "$uid" 'any(.[]; .uid == $uid)'
done
check_jq "templates keep their \$labels" "$rules" \
    'any(.[]; .annotations.summary == "Passel container {{ $labels.service }} is not healthy")'
check_jq "the Telegram contact point is provisioned, with the chat from monitoring.env" \
    "$(grafana /api/v1/provisioning/contact-points | tr -d '\r')" \
    'any(.[]; .type == "telegram" and (.settings.chatid | tostring) == "-1001234567890")'

# --- Alloy and the containers ---------------------------------------------------------------------------------------

echo "--- shipping containers' logs"
# A request line exactly as the API writes it in Production, but for the status
request() {
    printf '{"EventId":1330097018,"LogLevel":"Information","Category":"Passel.Api.Requests","Message":"GET /api/items responded %s in 3 ms (aborted: False)","State":{"Method":"GET","Route":"/api/items","StatusCode":%s,"DurationMs":3,"Aborted":false,"{OriginalFormat}":"{Method} {Route} responded {StatusCode} in {DurationMs} ms (aborted: {Aborted})"}}' "$1" "$1"
}
# A client error report exactly as the API logs it in Production (ClientErrorTests), from a client, with a version,
# message and stack already JSON-escaped
client_error() {
    printf '{"EventId":1,"LogLevel":"Error","Category":"Passel.Api.ClientErrors","Message":"Client error in %s %s","State":{"Client":"%s","AppVersion":"%s","ErrorMessage":"%s","Stack":"%s","{OriginalFormat}":"Client error in {Client} {AppVersion}"}}' \
        "$1" "$2" "$1" "$2" "$3" "$4"
}
# The largest report the API takes: a 32-character version, and a message of 500 and a stack of 2,000 characters
# that the formatter escapes as \uXXXX, about 15 KB. Docker splits a line at 16 KB
largest_version=$(printf '9%.0s' $(seq 1 24))$run_id
largest_message=$(printf '\\u00E9%.0s' $(seq 1 500))
largest_stack=$(printf '\\u2028%.0s' $(seq 1 2000))
api_lines=$(
    for status in 200 500 502 503 500; do request "$status"; echo; done
    printf '{"EventId":2,"LogLevel":"Error","Category":"Passel.Api.Test","Message":"test-error-%s"}\n' "$run_id"
    for _ in $(seq 1 10); do client_error web 1.4.0 "TypeError: x is undefined" '    at render (feed.js:1:2)'; echo; done
    client_error extension "$largest_version" "$largest_message" "$largest_stack"; echo
    for _ in $(seq 1 3); do client_error android 1.4.0+12 "FormatException" ''; echo; done
)
other_line="pmt-other-$run_id"
# Made-up SAS tokens, never a real one: in a plain URL, and after a non-Azure URL's &, as .NET's JSON escapes it
fake_signature="FakeSig$run_id"
sas_lines=$(
    printf 'passel-backup: Fatal: GET https://example.blob.core.windows.net/restic/keys/k?sv=2024-01-01&sp=rl&sig=%s%%3D failed %s\n' \
        "$fake_signature" "sas-$run_id"
    printf '{"LogLevel":"Warning","Message":"https://example.test/x?a=1\\u0026sig=%s2 sas-%s"}\n' "$fake_signature" "$run_id"
    # Signatures on their own, at the start of a line and after a space
    printf 'sig=%s3 sas-%s\n' "$fake_signature" "$run_id"
    printf 'SAS: sig=%s4 sas-%s\n' "$fake_signature" "$run_id"
    # A signature with JSON's escapes of + and / in it: none of it may come out
    printf '{"LogLevel":"Warning","Message":"https://example.test/x?sig=Head\\u002B\\/%s\\u0026b=1 sas-%s"}\n' \
        "$fake_signature" "$run_id"
)

run_logging() {
    local name=$1 project=$2 service=$3 text=$4
    containers+=("$name")
    docker run --detach --name "$name" \
        --label "com.docker.compose.project=$project" --label "com.docker.compose.service=$service" \
        --log-driver json-file --log-opt labels=com.docker.compose.project,com.docker.compose.service \
        "$ALPINE_IMAGE" sh -c 'printf "%s\n" "$0"; sleep 600' "$text" >/dev/null
}
run_logging "pmt-api-$run_id" passel api "$api_lines"
run_logging "pmt-other-$run_id" some-other-stack app "$other_line"
run_logging "pmt-sas-$run_id" passel web "$sas_lines"

wait_for_lines "an API container's lines reach Loki, with their level" \
    "{job=\"docker\", project=\"passel\", service=\"api\", level=\"Error\"} |= \"test-error-$run_id\"" 1
wait_for_lines "the 5xx lines parse" \
    '{job="docker", project="passel", service="api"} | json | Category="Passel.Api.Requests" | State_StatusCode >= 500 | State_Aborted!="true"' 4
wait_for_lines "the largest client error reaches Loki as one line, with its level, and parses" \
    "{job=\"docker\", project=\"passel\", service=\"api\", level=\"Error\"} | json | __error__=\"\" | Category=\"Passel.Api.ClientErrors\" | State_AppVersion=\"$largest_version\"" 1
check "the largest client error isn't split" \
    test "$(count_lines "{job=\"docker\", project=\"passel\", service=\"api\"} |= \"Client error in extension $largest_version\" |= \"{OriginalFormat}\"")" -eq 1
wait_for_lines "the lines with SAS tokens reach Loki" "{job=\"docker\", project=\"passel\"} |= \"sas-$run_id\"" 5
check "a SAS token's signature is redacted before Loki" test "$(count_lines "{job=\"docker\"} |= \"$fake_signature\"")" -eq 0
check "an Azure URL's whole query string is redacted" test \
    "$(count_lines "{job=\"docker\"} |= \"sas-$run_id\" |= \"core.windows.net/restic/keys/k?REDACTED failed\"")" -eq 1
check "a signature with JSON escapes in it is redacted up to the escaped &" test \
    "$(count_lines "{job=\"docker\"} |= \"sas-$run_id\" |= "'`sig=REDACTED\u0026b=1`')" -eq 1
check "another project's container is dropped" test "$(count_lines "{job=\"docker\"} |= \"$other_line\"")" -eq 0
check "a project that is neither passel nor passel-monitoring is dropped" test "$(count_lines "{job=\"docker\", project=\"$PROJECT\"}")" -eq 0

# --- The rules ------------------------------------------------------------------------------------------------------

echo "--- the probe's lines and the rules"
probe_output=$(PASSEL_PROBE_PROJECT="$PROJECT-nothing" PASSEL_PROBE_HOST=localhost bash "$repo/deploy/server/passel-probe")
check "the probe reports a missing container" grep -qx "check=container service=api health=missing state=missing" \
    <<<"$probe_output"
check "the probe reports a disk" grep -qE "^check=disk path=/[^ ]* used_percent=[0-9]+ available_kb=[0-9]+$" \
    <<<"$probe_output"
check "the probe reports a site it can't reach without days left" \
    grep -qx "check=certificate host=localhost error=unreachable" <<<"$probe_output"

# A certificate about to expire, as the probe reports one
probe_output+=$'\ncheck=certificate host=passel.link days_left=3'

now=$(stack_now)
mapfile -t probe_lines <<<"$probe_output"
# Two rounds of the probe, a minute apart, as one push: an evaluation sees both or neither. In them, a disk and a
# certificate that were bad a minute ago and are fine now: the rules read the latest value, not the worst in the
# window, so neither may alert
probe_round() {
    local at=$1 line
    shift
    for line in "${probe_lines[@]}" "$@"; do printf '%s %s\n' "$at" "$line"; done
}
mapfile -t pushed < <(
    probe_round "$((now - 60))000000000" \
        "check=disk path=/pmt-recovered used_percent=97 available_kb=10" \
        "check=certificate host=renewed.example days_left=2"
    probe_round "${now}000000000" \
        "check=disk path=/pmt-recovered used_percent=40 available_kb=900" \
        "check=certificate host=renewed.example days_left=89"
)
push_probe_lines "${pushed[@]}"

# Grafana evaluates every minute, at a tick it then queries Loki for, spread over the next few seconds. Every
# assertion below reads one evaluation whose tick came after the push, so it saw every line above: the rules with no
# "for" fire, the ones with a "for" are pending, and the silence rule is quiet. Earlier evaluations, before the lines
# arrived, leave instances in states such as "Normal (NoData)", with none of the rule's labels
evaluated_after=$(($(stack_now) + 1))
evaluated=false
for _ in $(seq 1 50); do
    snapshot=$(grafana /api/prometheus/grafana/api/v1/rules | tr -d '\r')
    if jq -e --argjson after "$evaluated_after" \
        '[.data.groups[] | select(.name == "passel") | .rules[].lastEvaluation | sub("\\.[0-9]+"; "") |
            if startswith("0001-") then 0 else fromdateiso8601 end] | length > 0 and all(. >= $after)' \
        <<<"$snapshot" >/dev/null; then
        evaluated=true
        break
    fi
    sleep 5
done
[[ $evaluated == true ]] || not_ok "Grafana evaluates every rule after the probe's lines reach Loki"
current=$(jq -r '.data.groups[] | select(.name == "passel") | .rules[] | "\(.name)=\(.state)"' <<<"$snapshot")
echo "$current"
want_firing=("Passel API 5xx responses" "Passel API error logged" "Passel client errors spike")
want_active=("Passel container unhealthy" "Passel certificate expiring")
for rule in "${want_firing[@]}"; do
    check "the rule '$rule' fires" grep -qx "$rule=firing" <<<"$current"
done
for rule in "${want_active[@]}"; do
    check "the rule '$rule' goes off" grep -qE "^$rule=(pending|firing)$" <<<"$current"
done
check "the rule 'Passel monitoring silent' stays quiet" grep -qx "Passel monitoring silent=inactive" <<<"$current"
# An instance is quiet in any Normal state: "Normal", or "Normal (NoData)" and the like
active='def active: .state | startswith("Normal") | not;'
check_jq "a disk that recovered doesn't alert" "$snapshot" "$active"'
    [.data.groups[].rules[].alerts[]? | select(.labels.path == "/pmt-recovered" and active)] | length == 0'
check_jq "a renewed certificate doesn't alert" "$snapshot" "$active"'
    [.data.groups[].rules[].alerts[]? | select(.labels.host == "renewed.example" and active)] | length == 0'
check_jq "the expiring certificate alerts by its host" "$snapshot" "$active"'
    any(.data.groups[].rules[].alerts[]?; .labels.host == "passel.link" and active)'
# Ten from the web app, one from the extension and three from Android: the rule counts by client
check_jq "ten client errors from one client alert for that client only" "$snapshot" "$active"'
    [.data.groups[].rules[] | select(.name == "Passel client errors spike") | .alerts[]? | select(active) | .labels.State_Client] == ["web"]'
health=$(jq -r '.data.groups[] | select(.name == "passel") | .rules[] | select(.health != "ok") | "\(.name): \(.lastError)"' \
    <<<"$snapshot")
check "every rule evaluates without an error" test -z "$health"
[[ -z $health ]] || echo "$health" >&2

# --- Changing the admin password ------------------------------------------------------------------------------------

echo "--- reset-password"
new_password=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
sed -i "s|^GF_SECURITY_ADMIN_PASSWORD=.*|GF_SECURITY_ADMIN_PASSWORD=$new_password|" "$work/monitoring.env"
if monitoring reset-password >"$work/out" 2>&1; then
    password=$new_password
    check_jq "reset-password sets the password now in monitoring.env" "$(grafana /api/user | tr -d '\r')" '.login == "admin"'
else
    not_ok "reset-password: $(tail -n 3 "$work/out")"
fi

echo "monitoring tests: $passed passed, $failed failed"
[[ $failed -eq 0 ]]
