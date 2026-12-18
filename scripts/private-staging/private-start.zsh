#!/bin/zsh
set -eu
umask 077
cd "${0:A:h}"
[[ ! -e stop-private ]]
tailscale status --json | python3 -c 'import os,json,sys;d=json.load(sys.stdin);assert d["BackendState"]=="Running" and d["Self"]["DNSName"].rstrip(".")==os.environ["FN_STAGE_HOST"]'
tailscale serve status --json | python3 -c 'import json,sys;assert "8443" not in json.dumps(json.load(sys.stdin))'
for port in 54390 54391 54392 54394 54412;do if nc -z 127.0.0.1 "$port";then echo "Port $port in use";exit 1;fi;done
zsh private.sh >private-start.log 2>&1 &
backend=$!
finish(){
 if [[ -n "${proxy:-}" ]]; then kill -INT "$proxy" 2>/dev/null || true;fi
 if kill -0 "$backend" 2>/dev/null; then touch stop-private;wait "$backend" || true;fi
 if [[ -n "${proxy:-}" ]]; then wait "$proxy" || true;fi
 if [[ -f stop-private ]]; then mv stop-private "stopped-$(date +%s)";fi
}
trap finish EXIT
for i in {1..150};do kill -0 "$backend";grep -q '^READY' private-start.log && break;sleep .2;done
grep -q '^READY' private-start.log
python3 serve-private.py >serve-private.log 2>&1 &
proxy=$!
curl --max-time 18 --retry 3 --retry-all-errors --fail --silent --show-error "https://${FN_STAGE_HOST}:8443/health"
SSL_CERT_FILE=/etc/ssl/cert.pem python3 check-private.py
wait "$proxy"
proxy=""
