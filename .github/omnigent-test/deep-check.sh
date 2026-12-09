#!/usr/bin/env bash
# Fork-only test: checks the Omnigent guest that pve-run-script.sh left behind.
# Usage: deep-check.sh <yes|no>  (the var_omnigent_runner value of the build)
set -uo pipefail
RUNNER="${1:?yes or no}"
ct=$(incus list -c n -f csv | head -n1)
[[ -n "$ct" ]] || { echo "FAIL no guest left"; exit 1; }
fails=0
x() { incus exec "$ct" -- bash -c "$1"; }
check() {
  local name=$1 out
  if out=$(x "$2" 2>&1); then echo "PASS $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi
  [[ -n "$out" ]] && sed 's/^/    /' <<<"$out" | head -n 40
}
info() { echo "INFO $1"; x "$2" 2>&1 | sed 's/^/    /' | head -n 40; }
PY=/opt/omnigent/.venv/bin/python
HOSTS="T=\$($PY -c \"from omnigent.cli_auth import load_token; print(load_token('http://127.0.0.1:8000'))\"); curl -fsS -H \"Authorization: Bearer \$T\" http://127.0.0.1:8000/v1/hosts"

all() {
  check "server active" "systemctl is-active omnigent-server"
  check "health" "curl -fsS http://127.0.0.1:8000/health"
  check ".env mode 600" "[[ \$(stat -c %a /opt/omnigent_data/.env) == 600 ]]"
  check "admin password set" "grep -qE '^OMNIGENT_ACCOUNTS_INIT_ADMIN_PASSWORD=.{12,}' /opt/omnigent_data/.env"
  check "web UI served" "curl -fsS http://127.0.0.1:8000/ | grep -qi '<html'"
  check "version file" "cat ~/.omnigent-server"
  check "no failed units" "[[ -z \$(systemctl list-units --failed --plain --no-legend) ]]"
  if [[ "$RUNNER" == "yes" ]]; then
    check "host active" "systemctl is-active omnigent-host"
    check "host restarts = 0" "[[ \$(systemctl show -p NRestarts --value omnigent-host) == 0 ]]"
    check "refresh grant stored" "$PY -c \"import json,pathlib; d=json.loads(pathlib.Path('/root/.omnigent/auth_tokens.json').read_text()); e=d['http://127.0.0.1:8000']; assert e.get('refresh_token'); print({k: (v if k in ('user_id','expires_at') else '***') for k, v in e.items()})\""
    check "host registered online" "$HOSTS | $PY -c \"import json,sys; h=json.load(sys.stdin)['hosts']; print(json.dumps(h, indent=1)[:3000]); assert any(x.get('status') == 'online' for x in h)\""
    check "claude installed" "claude --version"
    check "codex installed" "codex --version"
    check "bwrap works" "bwrap --ro-bind / / --dev /dev --proc /proc --unshare-pid --unshare-net true"
    check "host unit sets IS_SANDBOX=1" "systemctl show -p Environment --value omnigent-host | grep -qw IS_SANDBOX=1"
    check "claude bypass passes root gate (host env)" "cd /tmp && out=\$(env \$(systemctl show -p Environment --value omnigent-host) timeout 60 claude -p hi --dangerously-skip-permissions 2>&1); echo \"\$out\"; ! grep -q 'root/sudo' <<<\"\$out\""
    info "codex exec as root (no credentials)" "cd /tmp && timeout 60 codex exec --skip-git-repo-check hi </dev/null; echo exit=\$?"
    info "host log" "journalctl -u omnigent-host --no-pager -n 60"
  else
    check "host not enabled" "! systemctl is-enabled -q omnigent-host"
    check "host not running" "! systemctl is-active -q omnigent-host"
    check "no node" "! command -v node"
  fi
  info "server log" "journalctl -u omnigent-server --no-pager -n 40"
  info "resources" "free -m; df -h /; du -sh /opt/omnigent /usr/lib/node_modules 2>/dev/null"
}

echo "=== guest $ct, runner=$RUNNER: after install and updates"
all
echo "=== restart guest"
incus restart "$ct"
for _ in $(seq 60); do x "curl -fsS http://127.0.0.1:8000/health" &>/dev/null && break; sleep 2; done
sleep 20
echo "=== after restart"
all
echo "=== $fails failed check(s)"
exit $((fails > 0))
