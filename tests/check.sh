#!/usr/bin/env bash
set -u

PUB_IP="${UGW_PUBLIC_IP:?Не задана переменная UGW_PUBLIC_IP}"
DOMAIN="${DOMAIN:?Не задана переменная DOMAIN}"
DASH_USERNAME="${DASH_USERNAME:?Не задана переменная DASH_USERNAME}"
DASH_PASSWORD="${DASH_PASSWORD:?Не задана переменная DASH_PASSWORD}"
BASTION_SSH_PORT="${BASTION_PORT:-2222}"
APP1_IP="${APP1_IP:-10.10.20.11}"
APP2_IP="${APP2_IP:-10.10.20.12}"
MONITORING_IP="${MONITORING_IP:-10.10.30.12}"
CHECK_MONITORING="${CHECK_MONITORING:-1}"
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
  timeout 30 ssh \
    -o BatchMode=yes \
    -o LogLevel=ERROR \
    -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null \
    -o GlobalKnownHostsFile=/dev/null \
    -o "ProxyCommand=ssh -o BatchMode=yes -o LogLevel=ERROR -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null -p ${BASTION_SSH_PORT} -W %h:%p ops@${PUB_IP}" \
    "ops@${target}" "$@"
}

check_linux_dash() {
  local http_code
  http_code="$(printf 'header = "Authorization: Basic %s"\n' "$(printf '%s:%s' "$DASH_USERNAME" "$DASH_PASSWORD" | base64 -w0)" | curl -sS -K - -L -o /dev/null -w '%{http_code}' -m 10 "https://${DOMAIN}/dash/?trace=${TRACE_ID}")"

  if [[ "$http_code" == "200" ]]; then
    log_ok "панель Linux-dash через ugw (trace=${TRACE_ID})"
  else
    log_fail "панель (HTTP код: ${http_code:-нет ответа})"
  fi
}

check_whoami_http() {
  local response
  response="$(curl -fsS -m 10 "https://${DOMAIN}/whoami?trace=${TRACE_ID}")"
  if grep -iqE 'RemoteAddr|X-Forwarded-For' <<< "$response" \
    && grep -Fq "trace=${TRACE_ID}" <<< "$response"; then
    log_ok "whoami: адрес и заголовки (trace=${TRACE_ID})"
  else
    log_fail "whoami"
  fi
}

check_redirects() {
  local http_location https_location
  http_location="$(curl -sS -o /dev/null -w '%{redirect_url}' -m 10 "http://${DOMAIN}/")"
  https_location="$(curl -sS -o /dev/null -w '%{redirect_url}' -m 10 "https://${DOMAIN}/")"
  if [[ "$http_location" == "https://${DOMAIN}/whoami" && "$https_location" == "https://${DOMAIN}/whoami" ]]; then
    log_ok "HTTP и корень домена перенаправляют на HTTPS /whoami"
  else
    log_fail "редиректы: HTTP=${http_location:-нет}, HTTPS=${https_location:-нет}"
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
    -o LogLevel=ERROR \
    -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null \
    -o GlobalKnownHostsFile=/dev/null \
    -p "$BASTION_SSH_PORT" \
    "ops@${PUB_IP}" \
    'hostname' | grep -q 'bastion'; then
    log_ok "SSH до бастиона через DNAT"
  else
    log_fail "SSH до бастиона"
  fi
}

check_app1_proxycommand() {
  if ssh_via_bastion "$APP1_IP" 'curl -fsS -o /dev/null localhost/dash'; then
    log_ok "app1 доступен через ProxyCommand"
  else
    log_fail "ProxyCommand до app1"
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
    | grep -Eq '"GET /[^ ]* HTTP/'; then
    log_ok "логи app2 (whoami): найдена запись HTTP-запроса"
  else
    log_fail "логи app2 (whoami): запись HTTP-запроса не найдена в docker logs whoami"
  fi
}

check_monitoring_containers() {
  local running container
  local -a missing=()
  if ! running="$(ssh_via_bastion "$MONITORING_IP" 'docker ps --format "{{.Names}}"')"; then
    log_fail "monitoring: не удалось получить список контейнеров по SSH"
    return
  fi

  for container in victoriametrics loki alloy grafana; do
    if ! grep -Fxq "$container" <<< "$running"; then
      missing+=("$container")
    fi
  done

  if [[ "${#missing[@]}" -eq 0 ]]; then
    log_ok "monitoring: контейнеры victoriametrics, loki, alloy, grafana запущены"
  else
    log_fail "monitoring: не запущены контейнеры: ${missing[*]}"
  fi
}

check_monitoring_health() {
  local entry name cmd attempt healthy
  local -a checks=(
    "rsyslog|systemctl is-active --quiet rsyslog && ss -lun | grep -qE ':514([[:space:]]|\$)'"
    "node-exporter|curl -fsS -m 5 http://127.0.0.1:9100/metrics | grep '^node_' >/dev/null"
    "VictoriaMetrics|curl -fsS -m 5 http://127.0.0.1:8428/health | grep -qi '^OK'"
    "Loki|curl -fsS -m 5 http://127.0.0.1:3100/ready | grep -qi '^ready'"
    "Alloy|curl -fsS -m 5 http://127.0.0.1:12345/-/ready >/dev/null"
    "Grafana|curl -fsS -m 5 http://127.0.0.1:3000/grafana/api/health | grep -q '\"database\"'"
  )

  for entry in "${checks[@]}"; do
    name="${entry%%|*}"
    cmd="${entry#*|}"
    healthy=0
    for attempt in 1 2 3; do
      if ssh_via_bastion "$MONITORING_IP" "$cmd" >/dev/null; then
        healthy=1
        break
      fi
      if [[ "$attempt" -lt 3 ]]; then
        sleep 2
      fi
    done
    if [[ "$healthy" -eq 1 ]]; then
      log_ok "monitoring: сервис ${name} отвечает"
    else
      log_fail "monitoring: сервис ${name} недоступен"
    fi
  done
}

check_monitoring_metrics() {
  local result
  result="$(ssh_via_bastion "$MONITORING_IP" 'python3 -' <<'PY' || true
import json
import urllib.request

expected = {
    ("node_exporter", "monitoring"),
    ("node_exporter", "app1"),
    ("node_exporter", "app2"),
    ("nginx_exporter", "app1"),
}
data = json.loads(
    urllib.request.urlopen("http://127.0.0.1:8428/api/v1/query?query=up", timeout=5).read()
)
up = {
    (item["metric"].get("job"), item["metric"].get("host"))
    for item in data.get("data", {}).get("result", [])
    if item.get("value", [None, "0"])[1] == "1"
}
missing = sorted(f"{job}({host})" for job, host in expected - up)
print("OK" if not missing else " ".join(missing))
PY
)"

  if [[ "$result" == "OK" ]]; then
    log_ok "monitoring: VictoriaMetrics собирает метрики с monitoring, app1 (node+nginx) и app2 (node)"
  else
    log_fail "monitoring: нет активных метрик в VictoriaMetrics: ${result:-ошибка запроса}"
  fi
}

check_monitoring_logs() {
  local attempt syslog_ok=0 loki_ok=0 remote_log

  remote_log="/var/log/remote/${APP1_IP}.log"
  for attempt in 1 2 3 4; do
    if [[ "$syslog_ok" -eq 0 ]] && ssh_via_bastion "$MONITORING_IP" "tail -n 200 -- '${remote_log}' 2>/dev/null" \
      | grep -Fq "trace=${TRACE_ID}"; then
      syslog_ok=1
    fi

    if [[ "$syslog_ok" -eq 1 && "$loki_ok" -eq 0 ]]; then
      if ssh_via_bastion "$MONITORING_IP" "python3 - '${TRACE_ID}'" 2>/dev/null <<'PY'
import json
import sys
import time
import urllib.parse
import urllib.request

trace = sys.argv[1]
now = time.time_ns()
params = urllib.parse.urlencode({
    "query": f'{{job="syslog"}} |= "trace={trace}"',
    "start": str(now - 600 * 10**9),
    "end": str(now + 600 * 10**9),
    "limit": "5",
})
url = f"http://127.0.0.1:3100/loki/api/v1/query_range?{params}"
data = json.loads(urllib.request.urlopen(url, timeout=5).read())
sys.exit(0 if data.get("data", {}).get("result") else 1)
PY
      then
        loki_ok=1
        break
      fi
    fi

    if [[ "$attempt" -lt 4 ]]; then
      sleep 4
    fi
  done

  if [[ "$syslog_ok" -eq 1 ]]; then
    log_ok "monitoring (rsyslog): запрос trace=${TRACE_ID} принят в ${remote_log}"
  else
    log_fail "monitoring (rsyslog): запрос trace=${TRACE_ID} не найден в ${remote_log}"
  fi

  if [[ "$loki_ok" -eq 1 ]]; then
    log_ok "monitoring (Loki): запрос trace=${TRACE_ID} найден в потоке {job=\"syslog\"}"
  else
    log_fail "monitoring (Loki): запрос trace=${TRACE_ID} не найден в Loki"
  fi
}

main() {
  check_linux_dash
  check_whoami_http
  check_redirects
  check_port_closed 22 "порт 22 закрыт" "порт 22 открыт снаружи"
  check_port_closed 8001 "консоль ugw закрыта" "консоль ugw открыта снаружи"
  check_port_closed 8081 "прямой порт whoami закрыт" "прямой порт whoami открыт снаружи"
  check_port_closed 8080 "прямой порт Linux-dash закрыт" "прямой порт Linux-dash открыт снаружи"
  check_bastion_ssh
  check_app1_proxycommand
  check_whoami_container
  check_app1_logs
  check_app2_logs

  if [[ "$CHECK_MONITORING" == "1" ]]; then
    check_monitoring_containers
    check_monitoring_health
    check_monitoring_metrics
    check_monitoring_logs
  fi

  exit "$FAIL"
}

main "$@"
