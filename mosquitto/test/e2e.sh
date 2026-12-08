#!/bin/bash
# Tests the Mosquitto manifests in Docker, with the files themselves: the ConfigMap's
# configuration and ACL, the Deployment's image and init container, and the password loop of
# `make mosquitto-passwd`. Mounts are made as Kubernetes makes them: the Secret and ConfigMap
# files root-owned and read-only. It also starts today's broker (2.0.11, the committed
# configuration) to check that a retained message survives the upgrade.
# Needs docker, and kubectl with access to the cluster's API: kubectl parses the files and
# changes nothing. Run with `make mosquitto-test`;
# IMG=<image> tries another Mosquitto image.
set -u
R=$(cd "$(dirname "$0")/../.." && pwd); M=$R/mosquitto
W=$(mktemp -d)
K() { kubectl create --dry-run=client -o jsonpath="$1" -f "$2"; }
K '{.data.mosquitto\.conf}' $M/configmap.yaml > "$W/mosquitto.conf"
K '{.data.acl}' $M/configmap.yaml > "$W/acl"
git -C $R show HEAD:mosquitto/configmap.yaml | K '{.data.mosquitto\.conf}' - > "$W/old.conf"
SHIP=$(K '{.spec.template.spec.containers[0].image}' $M/deployment.yaml)
INIT_IMG=$(K '{.spec.template.spec.initContainers[0].image}' $M/deployment.yaml)
INIT=$(K '{.spec.template.spec.initContainers[0].command[2]}' $M/deployment.yaml)
LOOP=$(make -s -C $R -n mosquitto-passwd | grep 'exec -it' | sed -E "s/.*sh -c '(.*)'$/\1/")
IMG=${IMG:-$SHIP}; [ "$IMG" != "$SHIP" ] && INIT_IMG=$IMG
echo "image $IMG (manifest: $SHIP, init: $INIT_IMG)"

cleanup() { docker rm -f mosquitto-e2e mosquitto-e2e-old >/dev/null 2>&1; for x in cfg secret auth data inc oldcfg; do docker volume rm -f mosquitto-e2e-$x >/dev/null 2>&1; done; }
cleanup; for x in cfg secret auth data inc oldcfg; do docker volume create mosquitto-e2e-$x >/dev/null; done
ok=0; bad=0
check() { local n=$1; shift; if "$@"; then echo "PASS  $n"; ok=$((ok+1)); else echo "FAIL  $n"; bad=$((bad+1)); fi; }
CFG() { echo "--mount type=volume,src=$1,dst=/mosquitto/config/$2,volume-subpath=$3,readonly"; }

# ConfigMap files: root-owned 0644, mounted read-only. Secret: root-owned 0400, made by the Makefile's loop.
tar -C "$W" -cf - mosquitto.conf acl old.conf | docker run --rm -i -v mosquitto-e2e-cfg:/c -v mosquitto-e2e-oldcfg:/o --entrypoint sh "$IMG" -c \
  'mkdir /src && tar -C /src -xf - && cp /src/mosquitto.conf /src/acl /c/ && cp /src/old.conf /o/mosquitto.conf && chown root:root /c/* /o/* && chmod 0644 /c/* /o/*'
# Each mosquitto_passwd reads ahead from a pipe, so feed each user's pair once the previous call has exited.
users=$( (printf 'hapw-test\nhapw-test\n'; sleep 2; printf 'tspw-test\ntspw-test\n') | docker run --rm -i -v mosquitto-e2e-secret:/s --entrypoint sh eclipse-mosquitto:2.0.23 -c \
  "$LOOP >/dev/null && cp /tmp/passwd /s/passwd && chown root:root /s/passwd && chmod 0400 /s/passwd && cut -d: -f1 /s/passwd | tr '\n' ' '")
check "make mosquitto-passwd's loop creates both users ($users)" test "$users" = "homeassistant tasmota "

# Today's broker: 2.0.11 with today's config.
docker run -d --name mosquitto-e2e-old $(CFG mosquitto-e2e-oldcfg mosquitto.conf mosquitto.conf) -v mosquitto-e2e-data:/mosquitto/data -v mosquitto-e2e-inc:/mosquitto/configinc eclipse-mosquitto:2.0.11 >/dev/null; sleep 1.5
docker exec mosquitto-e2e-old mosquitto_pub -h 127.0.0.1 -q 1 -r -t homeassistant/test/config -m retained-from-2.0.11
check "today's config already accepts a client that sends a password" docker exec mosquitto-e2e-old mosquitto_pub -h 127.0.0.1 -u tasmota -P tspw-test -q 1 -t stat/x -m y
docker stop mosquitto-e2e-old >/dev/null; docker rm mosquitto-e2e-old >/dev/null

# The init container, then the broker, with the Deployment's mounts.
check "init container copies both files" docker run --rm -v mosquitto-e2e-secret:/secret:ro --mount type=volume,src=mosquitto-e2e-cfg,dst=/config/acl,volume-subpath=acl,readonly -v mosquitto-e2e-auth:/mosquitto/auth --entrypoint sh "$INIT_IMG" -c "$INIT"
docker run -d --name mosquitto-e2e $(CFG mosquitto-e2e-cfg mosquitto.conf mosquitto.conf) \
  -v mosquitto-e2e-auth:/mosquitto/auth -v mosquitto-e2e-data:/mosquitto/data -v mosquitto-e2e-inc:/mosquitto/configinc "$IMG" >/dev/null; sleep 2
X() { docker exec mosquitto-e2e "$@"; }
HA="-h 127.0.0.1 -u homeassistant -P hapw-test"; TS="-h 127.0.0.1 -u tasmota -P tspw-test"
check "broker is running" test "$(docker inspect -f '{{.State.Running}}' mosquitto-e2e)" = true
[ "$(docker inspect -f '{{.State.Running}}' mosquitto-e2e)" = true ] || { echo "broker not running; stopping:"; docker logs mosquitto-e2e 2>&1 | tail -3; cleanup; rm -rf "$W"; exit 1; }
check "password and ACL files are mosquitto:mosquitto 600" test "$(X stat -c '%U:%G %a' /mosquitto/auth/passwd /mosquitto/auth/acl | sort -u)" = "mosquitto:mosquitto 600"
check "anonymous client is refused" bash -c 'docker exec mosquitto-e2e mosquitto_pub -h 127.0.0.1 -t x -m y 2>&1 | grep -q -i "not authori"'
check "wrong password is refused" bash -c 'docker exec mosquitto-e2e mosquitto_pub -h 127.0.0.1 -u homeassistant -P wrong -t x -m y 2>&1 | grep -q -i "not authori"'
check "retained message survives the upgrade from 2.0.11" test "$(X mosquitto_sub $HA -t homeassistant/test/config -C 1 -W 3)" = retained-from-2.0.11

X sh -c "mosquitto_sub $HA -t '#' -v -W 5 > /tmp/ha.out 2>&1" & sleep 1
for tm in stat/tasmota_t/POWER:ON tele/tasmota_t/STATE:tele tasmota/discovery/T1/config:disc homeassistant/switch/evil/config:evil cmnd/other/POWER:evil2; do
  X mosquitto_pub $TS -q 1 -t "${tm%%:*}" -m "${tm#*:}"; done; wait
H=$(X cat /tmp/ha.out)
check "tasmota publishes stat/ (HA receives)" grep -q '^stat/tasmota_t/POWER ON' <<<"$H"
check "tasmota publishes tele/ (HA receives)" grep -q '^tele/tasmota_t/STATE tele' <<<"$H"
check "tasmota publishes tasmota/discovery/ (HA receives)" grep -q '^tasmota/discovery/T1/config disc' <<<"$H"
check "tasmota cannot publish to homeassistant/ (HA was listening)" bash -c 'grep -q "^stat/" <<<"$1" && ! grep -q "^homeassistant/switch/evil" <<<"$1"' _ "$H"
check "tasmota cannot publish commands to cmnd/ (HA was listening)" bash -c 'grep -q "^stat/" <<<"$1" && ! grep -q "^cmnd/other" <<<"$1"' _ "$H"

X sh -c "mosquitto_sub $TS -t 'cmnd/tasmota_t/#' -v -C 1 -W 4 > /tmp/ts.out 2>&1" & sleep 1
X mosquitto_pub $HA -q 1 -t cmnd/tasmota_t/POWER -m TOGGLE; wait
check "tasmota receives its commands from HA" grep -q '^cmnd/tasmota_t/POWER TOGGLE' <<<"$(X cat /tmp/ts.out)"
X sh -c "mosquitto_sub $TS -t '#' -v -W 3 > /tmp/tsall.out 2>&1" & sleep 1
X mosquitto_pub $HA -q 1 -t homeassistant/status -m online; X mosquitto_pub $HA -q 1 -t cmnd/tasmota_t/Power2 -m ON; wait
TA=$(X cat /tmp/tsall.out); echo "      (tasmota subscribed to #: $(head -2 <<<"$TA" | tr '\n' ' '))"
check "tasmota cannot read homeassistant/, retained or live" bash -c '! grep -q "^homeassistant/" <<<"$1"' _ "$TA"

# Last wills are checked when the broker sends them: kill each client so its will goes out.
X sh -c "mosquitto_sub $HA -t 'tele/#' -t 'homeassistant/x' -v -W 6 > /tmp/will.out 2>&1" & sleep 1
X sh -c "mosquitto_sub $TS --will-topic tele/tasmota_t/LWT --will-payload Offline -t 'cmnd/tasmota_t/#' & p=\$!; sleep 1; kill -9 \$p"
X sh -c "mosquitto_sub $TS --will-topic homeassistant/x --will-payload evil-will -t 'cmnd/tasmota_t/#' & p=\$!; sleep 1; kill -9 \$p"
wait; WO=$(X cat /tmp/will.out)
check "tasmota's last will under tele/ reaches HA" grep -q '^tele/tasmota_t/LWT Offline' <<<"$WO"
check "a last will outside its topics is dropped" bash -c 'grep -q "^tele/tasmota_t/LWT" <<<"$1" && ! grep -q "evil-will" <<<"$1"' _ "$WO"

WARN=$(docker logs mosquitto-e2e 2>&1 | grep -i -E 'warn|error|unable' | grep -v -i 'not authori')
check "no warning or error in the broker log" test -z "$WARN"; [ -n "$WARN" ] && echo "$WARN" | sed -E 's/^[0-9]+: //' | sort -u | head -5
[ "$IMG" != "$SHIP" ] && docker logs mosquitto-e2e 2>&1 | grep -i -E 'persist|restor|\.db|version' | sed -E 's/^[0-9]+: //' | head -4
echo "$ok passed, $bad failed"
cleanup; rm -rf "$W"
[ "$bad" -eq 0 ]
