#!/bin/bash
# One cell of the proof: one set of certificate files at one clock.
#
# usage: cell.sh <present|fixed> <label> <"now" | "YYYY-MM-DD HH:MM:SS" (UTC)> <pass|fail>
#
# Starts the etcd-tls service of tests-integration/fixtures/docker-compose.yml
# from the given tree, with the runner's clock moved if a time is given, and
# records four checks:
#   verify       openssl verify of server.crt and client.crt against ca.crt
#   curl_strict  curl with --cacert: the client checks the server certificate
#   curl_k       curl -k with the client certificate: only the server checks
#   test         test_create_etcd_client_with_mtls_and_ca (if TEST_BIN is set)
# The clock is put back before the script ends.
set -u

files=$1
label=$2
at=$3
expect=$4

tree="$GITHUB_WORKSPACE/$files"
fx="$tree/tests-integration/fixtures"
certs="$fx/etcd-tls-certs"
out="$RUNNER_TEMP/out/$files-$label"
mkdir -p "$out"
url=https://127.0.0.1:2378
test_name=kv_backend::etcd::tests::test_create_etcd_client_with_mtls_and_ca

compose() { docker compose -f "$fx/docker-compose.yml" -p proof "$@"; }

real0=
restore() {
    if [ -n "$real0" ]; then
        up1=$(cut -d' ' -f1 /proc/uptime)
        back=$(awk -v r="$real0" -v a="$up0" -v b="$up1" 'BEGIN { printf "%d", r + (b - a) + 0.5 }')
        sudo date -u -s "@$back" > /dev/null
        real0=
        sudo systemctl start chrony 2> /dev/null || sudo timedatectl set-ntp true 2> /dev/null || true
        echo "clock put back: $(date -u '+%F %T') UTC"
    fi
}
trap restore EXIT

compose down -v --remove-orphans > /dev/null 2>&1

if [ "$at" != now ]; then
    sudo timedatectl set-ntp false 2> /dev/null || true
    sudo systemctl stop chrony systemd-timesyncd 2> /dev/null || true
    real0=$(date +%s)
    up0=$(cut -d' ' -f1 /proc/uptime)
    sudo date -u -s "$at" > /dev/null
fi

echo "::group::clock"
echo "host:       $(date -u '+%F %T') UTC"
if [ -x "$RUNNER_TEMP/now" ]; then
    secs=$("$RUNNER_TEMP/now")
    echo "Rust std::time::SystemTime::now(): $secs = $(date -u -d "@$secs" '+%F %T') UTC"
fi
echo "::endgroup::"

echo "::group::the files"
for f in ca server client; do
    echo "$f.crt: $(openssl x509 -in "$certs/$f.crt" -noout -enddate) sha256 $(sha256sum < "$certs/$f.crt" | cut -c1-16)"
done
echo "::endgroup::"

echo "::group::start etcd-tls"
compose up -d etcd-tls 2>&1
ready=no
for _ in $(seq 1 90); do
    if compose logs --no-color etcd-tls 2>&1 | grep -q 'ready to serve client requests'; then
        ready=yes
        break
    fi
    sleep 1
done
sleep 2
echo "etcd ready: $ready"
echo "container:  $(compose exec -T etcd-tls date -u '+%F %T' 2>&1) UTC"
echo "etcd's own log line:"
compose logs --no-color etcd-tls 2>&1 | grep 'ready to serve client requests' | tail -1
echo "::endgroup::"

echo "::group::openssl verify at this clock"
openssl verify -CAfile "$certs/ca.crt" "$certs/server.crt" "$certs/client.crt" 2>&1
verify=$?
echo "openssl verify: exit $verify"
echo "::endgroup::"

echo "::group::client checks the server certificate (curl --cacert, client certificate sent)"
curl -sS -m 20 --cacert "$certs/ca.crt" --cert "$certs/client.crt" --key "$certs/client-key.pem" "$url/health" 2>&1
curl_strict=$?
echo
echo "curl --cacert: exit $curl_strict"
echo "::endgroup::"

echo "::group::server checks the client certificate (curl -k, client certificate sent)"
curl -sS -m 20 -k --cert "$certs/client.crt" --key "$certs/client-key.pem" "$url/health" 2>&1
curl_k=$?
echo
echo "curl -k: exit $curl_k"
echo "etcd's log about refused connections:"
compose logs --no-color etcd-tls 2>&1 | grep -i 'rejected connection' | tail -3
echo "::endgroup::"

test=skipped
if [ -n "${TEST_BIN:-}" ]; then
    echo "::group::$test_name"
    (
        cd "$tree/src/common/meta" &&
            CARGO_MANIFEST_DIR="$tree/src/common/meta" GT_ETCD_TLS_ENDPOINTS="$url" \
                timeout 180 "$TEST_BIN" --exact "$test_name" --nocapture --test-threads=1
    ) > "$out/test.log" 2>&1
    test=$?
    cat "$out/test.log"
    echo "test binary: exit $test"
    if [ "$test" = 0 ] && ! grep -q 'test result: ok. 1 passed' "$out/test.log"; then
        echo "exit 0 but the test did not run"
        test=not-run
    fi
    echo "::endgroup::"
fi

compose logs --no-color etcd-tls > "$out/etcd.log" 2>&1
compose down -v > /dev/null 2>&1
restore

line="files=$files clock=$label expected=$expect etcd_ready=$ready verify=$verify curl_strict=$curl_strict curl_k=$curl_k test=$test"
echo "RESULT $line"
echo "$line" >> "$RUNNER_TEMP/out/results.txt"
exit 0
