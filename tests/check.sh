#!/usr/bin/env bash
set -u

PUB_IP="${UGW_PUBLIC_IP:?Не задана переменная UGW_PUBLIC_IP}"
BASTION_SSH_PORT="${BASTION_PORT:-2222}"
APP1_IP="${APP1_IP:-10.10.20.11}"
APP2_IP="${APP2_IP:-10.10.20.12}"
TRACE_ID="check-$(date +%s)-$$"
FAIL=0

log_ok() {
  echo "[ OK ] $1"
}

log_fail() {
  echo "[FAIL] $1"
  FAIL=1
}

ssh_via_bastion() {
  local target="$1"
  shift
  timeout 15 ssh \
    -o BatchMode=yes \
    -o StrictHostKeyChecking=no \
    -J "ops@${PUB_IP}:${BASTION_SSH_PORT}" \
    "ops@${target}" "$@"
}

check_linux_dash() {
  local http_code
  http_code="$(curl -s -o /dev/null -w '%{http_code}' -m 5 "http://${PUB_IP}/?trace=${TRACE_ID}")"

  if [[ "$http_code" == "200" ]]; then
    log_ok "панель Linux-dash через ugw (trace=${TRACE_ID})"
  else
    log_fail "панель (HTTP код: ${http_code:-нет ответа})"
  fi
}

check_whoami_http() {
  if curl -fsS -m 5 "http://${PUB_IP}:8081/?trace=${TRACE_ID}" | grep -iqE 'RemoteAddr|X-Forwarded-For'; then
    log_ok "whoami: адрес и заголовки (trace=${TRACE_ID})"
  else
    log_fail "whoami"
  fi
}

check_port_closed() {
  local port="$1"
  local ok_msg="$2"
  local fail_msg="$3"

  if timeout 5 bash -c 'true < "/dev/tcp/$1/$2"' _ "$PUB_IP" "$port" 2>/dev/null; then
    log_fail "$fail_msg"
  else
    log_ok "$ok_msg"
  fi
}

check_bastion_ssh() {
  if timeout 8 ssh \
    -o BatchMode=yes \
    -o StrictHostKeyChecking=no \
    -p "$BASTION_SSH_PORT" \
    "ops@${PUB_IP}" \
    'hostname' | grep -q 'bastion'; then
    log_ok "SSH до бастиона через DNAT"
  else
    log_fail "SSH до бастиона"
  fi
}

check_app1_proxyjump() {
  if ssh_via_bastion "$APP1_IP" 'curl -fsS -o /dev/null localhost'; then
    log_ok "app1 доступен через ProxyJump"
  else
    log_fail "ProxyJump до app1"
  fi
}

check_whoami_container() {
  if ssh_via_bastion "$APP2_IP" 'docker ps --format "{{.Names}}"' | grep -q 'whoami'; then
    log_ok "контейнер whoami запущен"
  else
    log_fail "контейнер whoami"
  fi
}

check_app1_logs() {
  local log_line
  log_line="$(ssh_via_bastion "$APP1_IP" \
    'tail -n 100 /var/log/nginx/lab_access.json 2>/dev/null || sudo tail -n 100 /var/log/nginx/lab_access.json' \
    | grep -F "trace=${TRACE_ID}" | tail -n 1)"

  if [[ -n "$log_line" ]] \
    && grep -q '"remote":' <<< "$log_line" \
    && grep -q '"xff":' <<< "$log_line" \
    && grep -q '"status":200' <<< "$log_line" \
    && grep -q '"rt":' <<< "$log_line"; then
    log_ok "логи app1 (nginx): запрос trace=${TRACE_ID} найден в lab_access.json"
  else
    log_fail "логи app1 (nginx): запрос trace=${TRACE_ID} не найден в /var/log/nginx/lab_access.json"
  fi
}

check_app2_logs() {
  if ssh_via_bastion "$APP2_IP" 'docker logs --tail 100 whoami 2>&1' \
    | grep -Fq "trace=${TRACE_ID}"; then
    log_ok "логи app2 (whoami): запрос trace=${TRACE_ID} найден в docker logs"
  else
    log_fail "логи app2 (whoami): запрос trace=${TRACE_ID} не найден в docker logs whoami"
  fi
}

main() {
  check_linux_dash
  check_whoami_http
  check_port_closed 22 "порт 22 закрыт" "порт 22 открыт снаружи"
  check_port_closed 8001 "консоль ugw закрыта" "консоль ugw открыта снаружи"
  check_bastion_ssh
  check_app1_proxyjump
  check_whoami_container
  check_app1_logs
  check_app2_logs

  exit "$FAIL"
}

main "$@"
