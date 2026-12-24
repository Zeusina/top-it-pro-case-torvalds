# Проверка стенда: `tests/check.sh`

Скрипт `tests/check.sh` проводит smoke-проверки по всему стенду: публикацию сервисов через `ugw`, закрытые порты снаружи, SSH через бастион, логи приложений и (если `CHECK_MONITORING=1`) стек мониторинга. Для связи HTTP-запросов с логами создаётся уникальный идентификатор `trace=check-<timestamp>-<pid>`. На первой ошибке скрипт не падает, проходит все проверки и выходит с кодом `1`, если провалилась хотя бы одна.

## Что проверяется

- `Linux-dash`: `https://<DOMAIN>/dash/?trace=<id>` с Basic Auth (идёт по редиректам `-L`, ждёт HTTP `200`).
- `whoami`: `https://<DOMAIN>/whoami?trace=<id>`. В ответе должны быть `RemoteAddr` или `X-Forwarded-For`, а также отправленный `trace`.
- Редиректы: и `http://<DOMAIN>/`, и `https://<DOMAIN>/` должны вести строго на `https://<DOMAIN>/whoami`.
- Закрытые порты снаружи: через TCP (`/dev/tcp`, таймаут 5 с) на `UGW_PUBLIC_IP` не должны открываться `22` (прямой SSH), `8001` (консоль `ugw`), `8081` (прямой `whoami`) и `8080` (прямой `Linux-dash`).
- Бастион и внутренние узлы: SSH по DNAT до `bastion` (порт `BASTION_PORT`, по умолчанию `2222`; сверяется `hostname`). Дальше через `ProxyCommand` (`ssh -W %h:%p`): на `app1` запрашивается `localhost/dash`, на `app2` проверяется, что запущен контейнер `whoami`.
- Логи приложений: на `app1` в последних 100 строках `/var/log/nginx/lab_access.json` (при необходимости через `sudo`) ищется `trace=<id>` вместе с полями `"remote":`, `"xff":`, `"status":200` и `"rt":`. На `app2` проверяется наличие HTTP-записи в последних 100 строках `docker logs whoami`. Лог `whoami` не содержит параметров запроса, поэтому связать эту запись с текущим `trace` нельзя.
- Мониторинг и SIEM (только при `CHECK_MONITORING=1`): на хосте `monitoring` скрипт проверяет запуск контейнеров `victoriametrics`, `loki`, `alloy` и `grafana`, активность `rsyslog` на UDP `514` и ответы `node-exporter` (`127.0.0.1:9100/metrics`), VictoriaMetrics (`:8428/health`), Loki (`:3100/ready`), Alloy (`:12345/-/ready`) и Grafana (`:3000/grafana/api/health`). Отдельно смотрит в VictoriaMetrics, что `up == 1` для `node_exporter` на `monitoring`, `app1`, `app2` и для `nginx_exporter` на `app1`. В конце делает до 4 попыток с паузой 4 с: ждёт `trace=<id>` в последних 200 строках `/var/log/remote/<APP1_IP>.log` и, когда строка появляется, проверяет Loki по `{job="syslog"}` в окне ±600 с (`limit=5`).

### Требования

- Локально нужны `bash`, `curl`, `ssh`, `timeout`, `grep`, `tail` и GNU `base64` (используется флаг `-w0`).
- На `monitoring` нужен `python3`: он опрашивает API VictoriaMetrics и Loki.
- Настроен вход по SSH-ключу для пользователя `ops` к бастиону и внутренним узлам (`app1`, `app2`, `monitoring`).
- Скрипт отключает проверку ключей SSH-хостов для бастиона и внутренних узлов. Это позволяет проверять пересозданный стенд, но не защищает от подмены сервера.

### Запуск

```bash
chmod +x tests/check.sh
UGW_PUBLIC_IP=203.0.113.10 DOMAIN=example.com DASH_USERNAME=admin DASH_PASSWORD='<пароль>' ./tests/check.sh
```

Необязательные переменные окружения:
- `BASTION_PORT`: порт DNAT для SSH до бастиона (по умолчанию `2222`).
- `APP1_IP`: внутренний IP `app1` (по умолчанию `10.10.20.11`).
- `APP2_IP`: внутренний IP `app2` (по умолчанию `10.10.20.12`).
- `MONITORING_IP`: внутренний IP `monitoring` (по умолчанию `10.10.30.12`).
- `CHECK_MONITORING`: `1` по умолчанию; задайте `0`, чтобы пропустить блок `monitoring`.

### Пример вывода

При успешном прохождении всех проверок (с `CHECK_MONITORING=1`):

```text
[ OK ] панель Linux-dash через ugw (trace=check-1734868800-12345)
[ OK ] whoami: адрес и заголовки (trace=check-1734868800-12345)
[ OK ] HTTP и корень домена перенаправляют на HTTPS /whoami
[ OK ] порт 22 закрыт
[ OK ] консоль ugw закрыта
[ OK ] прямой порт whoami закрыт
[ OK ] прямой порт Linux-dash закрыт
[ OK ] SSH до бастиона через DNAT
[ OK ] app1 доступен через ProxyCommand
[ OK ] контейнер whoami запущен
[ OK ] логи app1 (nginx): запрос trace=check-1734868800-12345 найден в lab_access.json
[ OK ] логи app2 (whoami): найдена запись HTTP-запроса
[ OK ] monitoring: контейнеры victoriametrics, loki, alloy, grafana запущены
[ OK ] monitoring: сервис rsyslog отвечает
[ OK ] monitoring: сервис node-exporter отвечает
[ OK ] monitoring: сервис VictoriaMetrics отвечает
[ OK ] monitoring: сервис Loki отвечает
[ OK ] monitoring: сервис Alloy отвечает
[ OK ] monitoring: сервис Grafana отвечает
[ OK ] monitoring: VictoriaMetrics собирает метрики с monitoring, app1 (node+nginx) и app2 (node)
[ OK ] monitoring (rsyslog): запрос trace=check-1734868800-12345 принят в /var/log/remote/10.10.20.11.log
[ OK ] monitoring (Loki): запрос trace=check-1734868800-12345 найден в потоке {job="syslog"}
```

Непройденные проверки выводятся с префиксом `[FAIL]`, а скрипт завершается с кодом `1`.
###  Диаграммы компонентов

Все соединения между сетями `wan`, `dmz` и `mgmt` проходят через `ugw`: межсетевой экран пропускает только то, что разрешено правилами из `scripts/ugw-rules.json`, а последнее правило `iac-deny-all` запрещает всё остальное.

```mermaid
flowchart LR
    Client(["Клиент<br/>браузер"])
    Admin(["Администратор<br/>адрес из admin_ips"])

    subgraph UGW["«component» ugw: UserGate NGFW"]
        direction TB
        RP["Reverse proxy<br/>TLS-сертификат домена, backend-профили"]
        FW["Межсетевой экран<br/>зоны Untrusted, DMZ, Management"]
        NAT["NAT<br/>DNAT :2222 на bastion, SNAT наружу"]
        LOGX["Экспорт журналов<br/>syslog UDP 514"]
        SNMPA["SNMPv3-агент"]
    end

    subgraph BASTION["«component» bastion, mgmt"]
        SSHB["sshd<br/>только ключи, PermitOpen на app1, app2, monitoring"]
    end

    subgraph APP1["«component» app1, dmz"]
        direction TB
        NGX["nginx<br/>:80 /dash/ с Basic Auth, :8082 редиректы"]
        DASH["Linux-dash<br/>127.0.0.1:8080"]
        NEXP1["node-exporter :9100"]
        NGXEXP["nginx-exporter :9113"]
        RSL1["rsyslog<br/>пересылка логов"]
    end

    subgraph APP2["«component» app2, dmz"]
        direction TB
        WHO["Контейнер traefik/whoami<br/>:8081"]
        NEXP2["node-exporter :9100"]
        RSL2["rsyslog<br/>пересылка логов"]
    end

    subgraph MON["«component» monitoring, mgmt"]
        direction TB
        RSLM["rsyslog<br/>приём UDP 514 в /var/log/remote"]
        ALLOY["Grafana Alloy"]
        LOKI["Loki<br/>логи, 7 дней"]
        VM["VictoriaMetrics<br/>метрики, 14 дней"]
        SNMPE["snmp-exporter :9116"]
        GRAF["Grafana :3000<br/>путь /grafana"]
        NEXPM["node-exporter :9100"]
    end

    Client -->|"HTTPS 443 /whoami, HTTP 80"| RP
    Admin -->|"HTTPS 443 /dash/, /grafana/"| RP
    Admin -->|"SSH :2222"| NAT

    RP --> FW
    NAT --> FW
    FW -->|"HTTP :80 /dash/ и :8082"| NGX
    FW -->|"HTTP :8081"| WHO
    FW -->|"HTTP :3000"| GRAF
    FW -->|"SSH :22"| SSHB

    NGX -->|"proxy_pass"| DASH
    NGXEXP -.->|"stub_status 127.0.0.1:8083"| NGX

    SSHB -->|"SSH :22"| APP1
    SSHB -->|"SSH :22"| APP2

    RSL1 -->|"UDP 514"| RSLM
    RSL2 -->|"UDP 514"| RSLM
    LOGX -->|"UDP 514"| RSLM
    RSLM -.->|"файлы /var/log/remote"| ALLOY
    ALLOY -->|"push"| LOKI

    VM -->|"scrape :9100"| NEXP1
    VM -->|"scrape :9113"| NGXEXP
    VM -->|"scrape :9100"| NEXP2
    VM -->|"scrape :9100"| NEXPM
    VM -->|"scrape /snmp"| SNMPE
    SNMPE -->|"SNMPv3"| SNMPA

    GRAF -->|"PromQL"| VM
    GRAF -->|"LogQL"| LOKI
```

Что связывает компоненты:

| Связь | Протокол | Кем разрешена |
|---|---|---|
| клиент → `ugw` → `app2` | HTTPS 443, затем HTTP 8081 | reverse proxy `iac-whoami-https`, firewall `iac-inbound-whoami` |
| администратор → `ugw` → `app1` | HTTPS 443, затем HTTP 80 | `iac-linuxdash-https`, `iac-inbound-linuxdash` (только `admin_ips`) |
| администратор → `ugw` → `monitoring` | HTTPS 443, затем HTTP 3000 | `iac-grafana-https`, `iac-inbound-grafana` (только `admin_ips`) |
| любой клиент → `app1` (редиректы) | HTTP 80 и HTTPS 443, затем HTTP 8082 | `iac-linuxdash`, `iac-root-https`, `iac-inbound-redirect` |
| администратор → `bastion` | SSH 2222 → 22 | DNAT `iac-dnat-bastion`, firewall `iac-inbound-ssh` |
| `bastion` → `app1`, `app2` | SSH 22 | `iac-bastion-ssh` |
| `dmz` → `monitoring` | UDP 514 | `iac-dmz-syslog` |
| `monitoring` → `app1`, `app2` | TCP 9100, 9113 | `iac-siem-node-exporter`, `iac-siem-nginx-exporter` |
| `dmz`, `mgmt` → интернет | TCP 80, 443, UDP/TCP 53 | `iac-web-egress`, `iac-dns-egress`, SNAT `iac-snat` |
| `dmz` → `mgmt` (всё остальное) | любой | запрещено, `iac-deny-dmz-mgmt` |
