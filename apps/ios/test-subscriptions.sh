#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
: "${1:?Supply the UDID of a dedicated booted simulator.}"
simulator="$1"
shift
fixture="$(mktemp -d)"
listener=""
cleanup() {
    if [[ -n "$listener" ]]; then kill "$listener" 2>/dev/null || true; fi
    rm -rf "$fixture"
}
trap cleanup EXIT
umask 077
cat >"$fixture/cert.conf" <<'CONF'
[req]
distinguished_name = names
[names]
[root]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
[server]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = IP:127.0.0.1
CONF
openssl req -new -x509 -newkey rsa:2048 -nodes -days 2 -sha256 \
    -config "$fixture/cert.conf" -extensions root -subj "/CN=XrayKeeper Tunnel Local Fixture CA" \
    -keyout "$fixture/ca.key" -out "$fixture/ca.crt" 2>/dev/null
openssl req -new -newkey rsa:2048 -nodes -sha256 -config "$fixture/cert.conf" \
    -subj "/CN=127.0.0.1" -keyout "$fixture/server.key" -out "$fixture/server.csr" 2>/dev/null
openssl x509 -req -in "$fixture/server.csr" -CA "$fixture/ca.crt" -CAkey "$fixture/ca.key" \
    -CAcreateserial -extfile "$fixture/cert.conf" -extensions server \
    -days 2 -sha256 -out "$fixture/server.crt" 2>/dev/null
xcrun simctl keychain "$simulator" add-root-cert "$fixture/ca.crt"
python3 -B fixtures/subscription_fixture.py --cert "$fixture/server.crt" --key "$fixture/server.key" --ready "$fixture/ready" &
listener="$!"
for attempt in {1..50}; do
    if [[ -s "$fixture/ready" ]]; then break; fi
    kill -0 "$listener"
    sleep 0.1
done
export TEST_RUNNER_XRAYKEEPER_FIXTURE_SUBSCRIPTION
TEST_RUNNER_XRAYKEEPER_FIXTURE_SUBSCRIPTION="$(cat "$fixture/ready")"
test -n "$TEST_RUNNER_XRAYKEEPER_FIXTURE_SUBSCRIPTION"
xcodebuild -project XrayKeeperTunnel.xcodeproj -scheme XrayKeeperTunnel -destination "id=$simulator" \
    CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- \
    -only-testing:XrayKeeperTunnelUITests/SubscriptionUITests "$@" test
