#!/usr/bin/env bash
set -u

PUB_IP="${UGW_PUBLIC_IP:?Не задана переменная UGW_PUBLIC_IP}"
BASTION_SSH_PORT="${BASTION_PORT:-2222}"
FAIL=0

log_ok() {
  echo "[ OK ] $1"
}

log_fail() {
  echo "[FAIL] $1"
  FAIL=1
}

check_linux_dash() {
  local http_code
  http_code="$(curl -s -o /dev/null -w '%{http_code}' -m 5 "http://${PUB_IP}/")"

  if [[ "$http_code" == "200" ]]; then
    log_ok "панель Linux-dash через ugw"
  else
    log_fail "панель (HTTP код: ${http_code:-нет ответа})"
  fi
}

check_whoami_http() {
  if curl -fsS -m 5 "http://${PUB_IP}:8081/" | grep -iqE 'RemoteAddr|X-Forwarded-For'; then
    log_ok "whoami: адрес и заголовки"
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
  if timeout 15 ssh \
    -J "ops@${PUB_IP}:${BASTION_SSH_PORT}" \
    'ops@10.10.20.11' \
    'curl -fsS -o /dev/null localhost'; then
    log_ok "app1 доступен через ProxyJump"
  else
    log_fail "ProxyJump до app1"
  fi
}

check_whoami_container() {
  if timeout 15 ssh \
    -J "ops@${PUB_IP}:${BASTION_SSH_PORT}" \
    'ops@10.10.20.12' \
    'docker ps --format "{{.Names}}"' | grep -q 'whoami'; then
    log_ok "контейнер whoami запущен"
  else
    log_fail "whoami"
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

  exit "$FAIL"
}

main "$@"