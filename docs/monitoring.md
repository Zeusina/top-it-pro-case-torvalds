# Виртуальная машина `monitoring`

## Назначение

На `monitoring` (`10.10.30.12`, сеть `mgmt`) работает стек сбора метрик и логов стенда. Сюда стекаются:

- системные логи по `rsyslog` (UDP `514`) от `app1`, `app2` и `ugw`;
- метрики ОС и Nginx с `app1`, `app2` и самой `monitoring`;
- метрики `ugw` по SNMPv3.

Наружу из всего стека опубликована только Grafana: через reverse proxy на `ugw` по адресу `https://<DOMAIN>/grafana/`. Доступ к ней ограничен списком `admin_ips`.

## Параметры ВМ

Конфигурация задаётся в [compute.tfvars](../terraform/environments/test/compute.tfvars) и подставляется в [main.tf](../terraform/main.tf).

| Параметр | Значение |
|---|---|
| Hostname / имя ВМ | `monitoring` |
| Образ | `Ubuntu 26.04 LTS 64-bit` (`public`) |
| Зона доступности | `ru-3b` |
| Flavor | `PRC20.2-2048` (2 vCPU, 2 ГБ RAM) |
| Загрузочный диск | `monitoring-boot`, 20 ГБ (`delete_on_termination = false`) |
| Сеть и IP | `mgmt` (`10.10.30.0/24`), статический IP `10.10.30.12` |
| Swap | 1 ГБ (`/swapfile`), `vm.swappiness = 10` |
| Шаблон cloud-init | `cloud-init/monitoring.yaml.tftpl` |
| Переменные шаблона | `hostname`, `app1_ip`, `app2_ip`, `monitoring_ip`, `domain`, `ugw_ip`, `ssh_public_keys`, `grafana_admin_password_b64`, `snmp_auth_password`, `snmp_priv_password` |

## Сетевые потоки и правила `ugw`

```mermaid
flowchart LR
    Admin((Администратор)) -->|HTTPS 443 /grafana/| UGW[ugw: reverse proxy]
    UGW -->|HTTP 3000| Grafana[grafana]
    Bastion[bastion 10.10.30.11] -->|SSH 22| Mon[monitoring 10.10.30.12]
    App1[app1 10.10.20.11] -->|UDP 514 syslog| Mon
    App2[app2 10.10.20.12] -->|UDP 514 syslog| Mon
    UGW -->|UDP 514 syslog| Mon
    Mon -->|TCP 9100 node_exporter| App1
    Mon -->|TCP 9100 node_exporter| App2
    Mon -->|TCP 9113 nginx_exporter| App1
    Mon -->|SNMPv3| UGW
```

SSH с бастиона (`10.10.30.11`) идёт напрямую внутри `mgmt`.

## Компоненты стека

На хосте ставятся пакеты `docker.io`, `docker-compose-v2`, `curl`, `rsyslog`, `prometheus-node-exporter` и `openssl`. Остальное запускается через [compose.yaml](../cloud-init/monitoring.yaml.tftpl#L632-L723) в `/opt/monitoring/compose.yaml`.

| Сервис | Образ / пакет | Порты на хосте | Лимиты памяти | Ретеншн / данные |
|---|---|---|---|---|
| `snmp-exporter` | `prom/snmp-exporter:v0.29.0` | только внутренняя сеть Docker (`9116`) | `128m` | `/opt/monitoring/snmp/snmp.yml` (`ro`, `0400`) |
| `victoriametrics` | `victoriametrics/victoria-metrics:v1.157.0` | `127.0.0.1:8428` | `512m`, `-memory.allowedBytes=256MB` | `14d`, `/opt/monitoring/data/victoriametrics` |
| `loki` | `grafana/loki:3.7.11` | `127.0.0.1:3100` | `512m` | `168h` (7 дней), `/opt/monitoring/data/loki` |
| `alloy` | `grafana/alloy:v1.22.0` | `127.0.0.1:12345` | `512m`, `memswap_limit: 768m` | `/opt/monitoring/data/alloy` |
| `grafana` | `grafana/grafana:13.3.2` | `127.0.0.1:3000`, `10.10.30.12:3000` | `1g`, `memswap_limit: 1536m` | `/opt/monitoring/data/grafana` |
| `rsyslog` | системный пакет | `UDP 514` | - | `/var/log/remote/*.log`, ротация 7 дней |
| `prometheus-node-exporter` | системный пакет | `TCP 9100` | - | отдаёт метрики самой ВМ |

Поскольку на ВМ всего 2 ГБ RAM, лимиты контейнеров и swap на 1 ГБ заданы сразу в cloud-init, чтобы Grafana и Alloy не уронили хост по OOM.

## Как устроен сбор метрик

VictoriaMetrics читает `/opt/monitoring/victoriametrics/scrape.yml` (`scrape_interval: 15s`, `scrape_timeout: 10s`) и опрашивает четыре джобы:

- `victoriametrics`: сама себя на `127.0.0.1:8428`, метка `host: monitoring`.
- `node_exporter`: `host.docker.internal:9100` (`monitoring`), `${app1_ip}:9100` (`app1`), `${app2_ip}:9100` (`app2`).
- `nginx_exporter`: `${app1_ip}:9113` (`app1`).
- `ugw`: идёт через `snmp-exporter:9116/snmp` с параметрами `auth=ugw_v3` и `module=usergate`.

Профиль `ugw_v3` в `/opt/monitoring/snmp/snmp.yml` (владелец `root:root`, права `0400`) использует SNMPv3 уровня `authPriv` (SHA + AES, пользователь `monitoring`). Собираются три gauge-метрики: `usergate_cpu_percent`, `usergate_memory_percent` и `usergate_log_disk_percent`.

## Как устроен сбор логов

1. `rsyslog` слушает `UDP 514` (`/etc/rsyslog.d/10-remote-udp.conf`) и раскладывает входящие сообщения от всех IP, кроме `127.0.0.1`, по файлам `/var/log/remote/%FROMHOST-IP%.log`.
2. `logrotate` (`/etc/logrotate.d/rsyslog-remote`) крутит эти файлы раз в сутки, хранит 7 архивов и сжимает старые.
3. Grafana Alloy (`/opt/monitoring/alloy/config.alloy`) каждые 5 секунд проверяет `/var/log/remote/*.log`, вешает метку `job="syslog"` и читает файлы с начала (`tail_from_end = false`).
4. Перед отправкой в Loki (`http://loki:3100/loki/api/v1/push`) Alloy размечает уровень `level`: по умолчанию `info`, при совпадении по регулярному выражению переопределяет на `warn`, `error` или `fatal`.
5. Loki хранит данные в TSDB (`schema: v13`, период индекса `24h`) на локальном диске с ретеншном `168h` и включённым компактором (`compaction_interval: 10m`).

Системные логи самой `monitoring` пишутся в `journald` (лимит `200M`, `7day`). Для Docker задан драйвер `json-file` с ротацией `10m` × `3` файла.

### Сбор метрик и логов (`monitoring`)

Это служебный поток без пользовательского запроса: данные собираются постоянно и затем читаются через Grafana

```mermaid
sequenceDiagram
    autonumber
    participant A1 as app1
    participant A2 as app2
    participant U as ugw
    participant FW as ugw: межсетевой экран
    participant R as monitoring: rsyslog
    participant AL as Alloy
    participant L as Loki
    participant VM as VictoriaMetrics
    participant SE as snmp-exporter

    par логи приложений
        A1->>FW: syslog UDP 514, системные логи и логи nginx
        A2->>FW: syslog UDP 514, системные логи
        Note over FW: Правило iac-dmz-syslog пропускает DMZ в MGMT только на monitoring
        FW->>R: сообщения
    and логи шлюза
        U->>R: экспорт журналов events, traffic, webaccess, UDP 514
    end
    R->>R: запись в /var/log/remote/IP-адрес.log
    AL->>R: чтение файлов /var/log/remote/*.log
    AL->>L: отправка строк, job="syslog"

    loop каждые 15 секунд
        VM->>FW: scrape app1:9100, app1:9113, app2:9100
        Note over FW: Правила iac-siem-node-exporter и iac-siem-nginx-exporter:<br/>источник только monitoring
        FW->>A1: запрос метрик
        FW->>A2: запрос метрик
        A1-->>VM: метрики node и nginx
        A2-->>VM: метрики node
        VM->>SE: scrape /snmp
        SE->>U: SNMPv3, authPriv
        U-->>SE: показатели UGW
        SE-->>VM: метрики usergate
    end
```

## Grafana и дашборды

Grafana запускается от пользователя `472:472` с `GF_SERVER_ROOT_URL=https://<DOMAIN>/grafana/` и `GF_SERVER_SERVE_FROM_SUB_PATH=true`. Регистрация пользователей, аналитика и проверка обновлений отключены.

Пароль администратора (`admin`) берётся из `/opt/monitoring/.env` (права `0600`). В `runcmd` он декодируется из `grafana_admin_password_b64` только если файл `.env` ещё не существует, поэтому повторный прогон не перезапишет локально изменённый пароль.

Источники данных провизионируются из `/opt/monitoring/grafana/provisioning/datasources/datasources.yaml` с `editable: false`:

- `VictoriaMetrics` (`uid: victoriametrics`, тип `prometheus`, по умолчанию, `POST`, `timeInterval: 15s`);
- `Loki` (`uid: loki`, тип `loki`).

В папку `Lab` подключаются два дашборда:

- `Lab Overview (VictoriaMetrics + Loki)` (`uid: lab-overview`): лежит прямо в cloud-init (`lab-overview.json`). Содержит панели доступности таргетов, CPU и памяти, Nginx RPS и активных соединений на `app1`, объёма логов по уровням, общего syslog и отдельный блок по UserGate (CPU/RAM/диск логов, `state-timeline` доступности SNMP и syslog). Фильтрация логов идёт через переменные `level`, `filename`, `search` и ad-hoc `filters`.
- `Node Exporter Full` (`uid: rYdddlPWk`): скачивается в `runcmd` с `grafana.com/api/dashboards/1860/revisions/latest/download`. Скрипт на Python заменяет `${ds_prometheus}` на `victoriametrics` и убирает переменную `ds_prometheus`.

## Порядок запуска в `runcmd`

1. Применяется `sysctl -p /etc/sysctl.d/99-monitoring.conf`, при отсутствии `/swapfile` создаётся swap на 1 ГБ.
2. Создаются каталоги `/var/log/remote` (`syslog:adm`, `0755`) и `/opt/monitoring/data/*` (для Loki выставляется владелец `10001:10001`, для Grafana `472:472`).
3. Формируется `/opt/monitoring/.env`, если его ещё нет.
4. Скачивается и патчится дашборд `Node Exporter Full`.
5. Перезапускаются `systemd-journald` и `ssh`, включаются `rsyslog` и `prometheus-node-exporter`.
6. Цикл ожидания (до 30 попыток по 10 секунд) проверяет доступность `https://registry-1.docker.io/v2/`.
7. Включается и перезапускается `docker`, пользователь `ops` добавляется в группу `docker`, после чего выполняется `docker compose -f /opt/monitoring/compose.yaml --env-file /opt/monitoring/.env up -d`.

### Запрос администратора к Grafana (`monitoring`)

Правило `iac-grafana-https` также ограничено списком `admin_ips`. Вход в саму Grafana защищён логином и паролем.

```mermaid
sequenceDiagram
    autonumber
    actor A as Администратор
    participant RP as ugw: reverse proxy
    participant FW as ugw: межсетевой экран
    participant G as monitoring: Grafana, порт 3000
    participant VM as VictoriaMetrics
    participant L as Loki

    A->>RP: GET https://DOMAIN/grafana/, TCP 443
    alt адрес источника не входит в admin_ips
        RP-->>A: отказ, правило iac-grafana-https не применяется
    else адрес входит в admin_ips
        Note over RP: Завершение TLS.<br/>Путь /grafana переписывается на monitoring/grafana
        RP->>FW: HTTP к 10.10.30.12:3000, из WAN в MGMT
        Note over FW: Правило iac-inbound-grafana: источник из admin_ips,<br/>цель monitoring, порт 3000
        FW->>G: GET /grafana/
        G-->>A: страница входа, пользователь admin
        A->>G: открытие дашборда Lab Overview или Node Exporter Full
        par метрики
            G->>VM: PromQL, http://victoriametrics:8428
            VM-->>G: временные ряды
        and логи
            G->>L: LogQL, http://loki:3100
            L-->>G: строки журналов
        end
        G-->>FW: HTML и данные дашборда
        FW-->>RP: ответ
        RP-->>A: 200 OK по HTTPS
    end
```

## Проверка

### Автотест Terraform

В [test_environment.tftest.hcl](../terraform/tests/test_environment.tftest.hcl) есть отдельный прогон `monitoring_memory_settings` и проверки внутри `test_environment`. Они подтверждают лимиты памяти и `vm.swappiness`, загрузку дашборда 1860, защиту существующего `.env`, права `0400` на `snmp.yml`, наличие панелей UserGate, обработку уровней в Alloy и переменные фильтрации в Grafana.

### Smoke-тесты (`tests/check.sh`)

Когда `CHECK_MONITORING=1` (значение по умолчанию), [check.sh](../tests/check.sh) ходит на `monitoring` через бастион и выполняет четыре проверки:

- `check_monitoring_containers`: запущены контейнеры `victoriametrics`, `loki`, `alloy` и `grafana` (контейнер `snmp-exporter` в этот список сейчас не включён).
- `check_monitoring_health`: отвечают `rsyslog` (UDP `514`), `node-exporter`, `VictoriaMetrics` (`/health`), `Loki` (`/ready`), `Alloy` (`/-/ready`) и `Grafana` (`/grafana/api/health`).
- `check_monitoring_metrics`: в VictoriaMetrics (`query=up`) имеют значение `1` цели `node_exporter(monitoring)`, `node_exporter(app1)`, `node_exporter(app2)` и `nginx_exporter(app1)`. Цель `ugw` скрипт не проверяет.
- `check_monitoring_logs`: тестовая метка `trace=<TRACE_ID>` доходит до `/var/log/remote/<APP1_IP>.log` и появляется в Loki в потоке `{job="syslog"}`.

### Ручная диагностика

```bash
# Подключение через бастион
ssh -J ops@<UGW_PUBLIC_IP>:2222 ops@10.10.30.12

# Состояние контейнеров
docker compose -f /opt/monitoring/compose.yaml ps

# Логи конкретного сервиса
docker logs --tail 50 alloy

# Активные таргеты в VictoriaMetrics
curl -s http://127.0.0.1:8428/api/v1/query?query=up

# Принятые файлы syslog
ls -lh /var/log/remote/
```

## Что учитывать при эксплуатации

- **Секрет в `user_data`.** Пароль Grafana передаётся через base64 в `runcmd`, а пароли SNMPv3 записываются прямо в `/opt/monitoring/snmp/snmp.yml`. Из-за этого менять их лучше осознанно и помнить, что они попадают в Terraform state и cloud-init.
- **Логи приложений в Docker.** Как и на `app2`, контейнеры используют `json-file`. В Loki через `rsyslog` попадают только системные логи и то, что явно отправлено по syslog (например, логи `app1` и `ugw`).
