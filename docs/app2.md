# Виртуальная машина `app2` (сервис `whoami`)

## 1. Зачем нужна `app2`

`app2` — это одна из двух защищаемых ВМ в сети `dmz`. На ней в Docker-контейнере крутится эхо-сервис `traefik/whoami`.

Сервис нужен для проверки работы периметра: в ответ на HTTP-запрос он возвращает информацию о подключении (`Hostname`, внутренние IP контейнера, `RemoteAddr` и заголовки, включая `X-Forwarded-For`). По этому ответу видно, что трафик проходит через шлюз `ugw`, а не напрямую на сервер.

Внешнего IP у `app2` нет. Наружу сервис опубликован через reverse proxy на `ugw` по адресу `https://<DOMAIN>/whoami` и доступен всем (в отличие от `/dash/` и `/grafana/`, которые ограничены списком `admin_ips`).

## 2. Основные параметры

Параметры задаются в `terraform/environments/test/compute.tfvars`, значения по умолчанию — в `terraform/modules/compute/variables.tf`.

| Параметр | Значение |
|---|---|
| Hostname / имя ВМ | `app2` |
| Образ | `Ubuntu 26.04 LTS 64-bit` (`public`) |
| Зона доступности | `ru-3b` |
| Flavor | `PRC20.2-2048` (2 vCPU, 2 ГБ RAM) |
| Загрузочный диск | `app2-boot`, 20 ГБ (создаётся отдельным ресурсом, `delete_on_termination = false`) |
| Сеть и IP | `dmz` (`10.10.20.0/24`), статический IP `10.10.20.12` |
| Теги | `preemptible` (по умолчанию) |
| Cloud-init шаблон | `cloud-init/app2.yaml.tftpl` |
| Передаваемые переменные | `hostname = "app2"`, `monitoring_ip = "10.10.30.12"`, `ssh_public_keys` (автоматически из `keys/*.pub`) |

В `terraform/main.tf` для `module.compute` указан параметр `wait_for` на завершение `terraform_data.ugw_bootstrap`. Загрузочный диск и сетевой порт могут создаться раньше, но сама ВМ `app2` поднимается уже после того, как на `ugw` настроены NAT и правила межсетевого экрана.

## 3. Как `app2` проходит через сеть и `ugw`

```mermaid
flowchart LR
    Client((Клиент)) -->|HTTPS 443 /whoami| UGW[ugw: reverse proxy]
    UGW -->|HTTP 8081| App2[app2 10.10.20.12: whoami]
    Admin((Администратор)) -->|SSH 2222 DNAT| Bastion[bastion 10.10.30.11]
    Bastion -->|SSH 22| App2
    Mon[monitoring 10.10.30.12] -->|TCP 9100 scrape| App2
    App2 -->|UDP 514 syslog| Mon
    App2 -->|TCP 80/443, DNS 53 via SNAT| Internet((Интернет))
```
### 3.2. Публичный запрос к `whoami`

Сервис доступен всем: правило `iac-whoami-https` не ограничивает адреса источника.

```mermaid
sequenceDiagram
    autonumber
    actor C as Клиент
    participant RP as ugw: reverse proxy
    participant FW as ugw: межсетевой экран
    participant A2 as app2: whoami, порт 8081
    participant M as monitoring

    C->>RP: GET https://DOMAIN/whoami, TCP 443
    Note over RP: Завершение TLS сертификатом домена.<br/>Правило iac-whoami-https, без ограничения по адресу.<br/>Путь /whoami переписывается на корень backend
    RP->>FW: HTTP к 10.10.20.12:8081, из WAN в DMZ
    Note over FW: Правило iac-inbound-whoami разрешает TCP 8081 до app2.<br/>Событие пишется в журнал
    FW->>A2: GET /
    Note over A2: Запрос пишется в docker logs, контейнер запущен с --verbose
    A2-->>FW: 200 OK, Hostname, IP, RemoteAddr и заголовки запроса
    FW-->>RP: ответ
    RP-->>C: 200 OK по HTTPS
    RP--)M: журнал webaccess, syslog UDP 514
```
### 3.3. Редиректы: HTTP на HTTPS и корень домена на `/whoami`

Редиректы выполняет `nginx` на `app1`, порт 8082. Для клиента результат одинаковый: он оказывается на `https://DOMAIN/whoami`.

```mermaid
sequenceDiagram
    autonumber
    actor C as Клиент
    participant RP as ugw: reverse proxy
    participant FW as ugw: межсетевой экран
    participant NG as app1: nginx, порт 8082

    rect rgba(128, 128, 128, 0.15)
    Note over C,NG: Вариант 1. Обращение по HTTP
    C->>RP: GET http://DOMAIN/ или любой путь, TCP 80
    Note over RP: Правило iac-linuxdash, порт 80, backend app1:8082
    RP->>FW: HTTP к 10.10.20.11:8082
    Note over FW: Правило iac-inbound-redirect
    FW->>NG: GET /
    NG-->>C: 301 на https://DOMAIN/whoami, для других путей на https://DOMAIN/путь
    end

    rect rgba(128, 128, 128, 0.15)
    Note over C,NG: Вариант 2. Корень домена по HTTPS
    C->>RP: GET https://DOMAIN/, TCP 443
    Note over RP: Правило iac-root-https.<br/>Корень переписывается на служебный путь /__ugw_https_root/
    RP->>FW: HTTP к 10.10.20.11:8082
    FW->>NG: GET /__ugw_https_root/
    NG-->>C: 301 на https://DOMAIN/whoami
    end

    C->>RP: GET https://DOMAIN/whoami
    Note over C,RP: Дальше запрос идёт по сценарию 3.1
```

В ответе поля `RemoteAddr` и `X-Forwarded-For` показывают, что запрос пришёл через `ugw`, а не напрямую на сервер. Это проверяет `check_whoami_http` в `tests/check.sh`.

### Доступ снаружи (публикация через `ugw`)

- В `scripts/ugw-rules.json` правило reverse proxy `iac-whoami-https` слушает `443` порт (HTTPS) на внешнем интерфейсе и перенаправляет запросы с `https://<DOMAIN>/whoami` на backend `iac-whoami-backend` (`10.10.20.12:8081`) с переписыванием пути.
- HTTP на порту `80` и корень `https://<DOMAIN>/` перенаправляются на `https://<DOMAIN>/whoami` (через порт `8082` на `app1`).
- Правило межсетевого экрана `iac-inbound-whoami` разрешает прохождение `TCP 8081` из зоны `WAN` в `DMZ` до `app2`.
- Старый прямой DNAT на порт `8081` (`iac-dnat-whoami`) убран — если он остался в старой конфигурации шлюза, `scripts/ugw-bootstrap.py` удаляет его автоматически.

### Внутренние потоки

Все правила заданы в `scripts/ugw-rules.json` и включают журналирование:

| Правило | Откуда | Куда | Порт | Зачем |
|---|---|---|---|---|
| `iac-bastion-ssh` | `bastion` (`10.10.30.11`, `mgmt`) | `app2` (`dmz`) | `TCP 22` | SSH-доступ только через бастион (`PermitOpen` на бастионе тоже содержит `10.10.20.12:22`) |
| `iac-web-egress` + `iac-snat` | `dmz` | `wan` | `TCP 80, 443` | Установка пакетов и загрузка образа Docker |
| `iac-dns-egress` | `dmz` | `wan` | `UDP/TCP 53` | Резолв доменных имён |
| `iac-dmz-syslog` | `dmz` | `monitoring` (`10.10.30.12`, `mgmt`) | `UDP 514` | Отправка системных логов по `rsyslog` |
| `iac-siem-node-exporter` | `monitoring` (`mgmt`) | `app2` (`dmz`) | `TCP 9100` | Сбор метрик хоста в VictoriaMetrics |
| `iac-deny-dmz-mgmt` | `dmz` | `mgmt` | любой | Блокирует весь остальной трафик из `dmz` в `mgmt` |

## 4. Что делает `cloud-init/app2.yaml.tftpl`

При первом запуске ВМ выполняются следующие шаги:

1. **Имя хоста и пользователь `ops`.**
   Задаётся hostname и создаётся пользователь `ops` (группа `sudo` без пароля, shell `/bin/bash`). Публичные SSH-ключи подставляются из локальной папки `keys/*.pub` (в CI/CD — из секрета `SSH_PUBLIC_KEYS`).
2. **Установка пакетов** (`package_update: true`):
   - `docker.io` — для запуска контейнера `whoami`;
   - `curl` — для проверки доступности Docker Registry;
   - `rsyslog` — для пересылки системных логов на `monitoring`;
   - `prometheus-node-exporter` — для отдачи метрик ОС на порту `9100`.
3. **Запись конфигов (`write_files`):**
   - `/etc/ssh/sshd_config.d/99-lab.conf` — запрещает вход по паролю и под `root`, разрешает только `ops`, включает `LogLevel VERBOSE`.
   - `/etc/docker/daemon.json` — настраивает драйвер `json-file` с ротацией логов контейнеров (`max-size: 10m`, `max-file: 3`).
   - `/etc/systemd/journald.conf.d/99-lab.conf` — включает сохранение журнала на диск с лимитами `200M` и `7day`.
   - `/etc/rsyslog.d/30-app2-forward.conf` — пересылает системные логи (`*.*`) по UDP на `${monitoring_ip}:514`.
4. **Команды при старте (`runcmd`):**
   - перезапускаются `systemd-journald` и `ssh`, включаются `rsyslog` и `prometheus-node-exporter`;
   - выполняется цикл ожидания выхода к `https://registry-1.docker.io/v2/` (до 30 попыток с паузой 10 секунд, то есть до 5 минут); флаг `-f` у `curl` не используется, так как без авторизации registry отвечает `401`, но сам факт ответа уже означает, что сеть работает;
   - включается и перезапускается `docker` (чтобы применился `/etc/docker/daemon.json`), пользователь `ops` добавляется в группу `docker` — это нужно, чтобы `tests/check.sh` мог вызывать `docker ps` и `docker logs` без `sudo`;
   - на всякий случай удаляется старый контейнер `whoami` (`docker rm -f whoami || true`) и запускается новый:

```bash
docker run -d --name whoami --restart always -p 8081:80 traefik/whoami:v1.11.0 --verbose
```

Коротко по флагам:
- `-d` — запуск в фоне;
- `--name whoami` — фиксированное имя контейнера (его же проверяет `tests/check.sh`);
- `--restart always` — автоматический перезапуск при падении или перезагрузке ВМ;
- `-p 8081:80` — проброс порта `8081` на ВМ к порту `80` внутри контейнера;
- `traefik/whoami:v1.11.0` — фиксированный тег образа (как требует карточка кейса);
- `--verbose` — заставляет `whoami` писать каждый HTTP-запрос в логи контейнера (без него `check.sh` не найдёт метку `trace=`).

## 5. Логи и мониторинг

- **Логи контейнера `whoami`:** пишутся локально через Docker-драйвер `json-file` (максимум 3 файла по 10 МБ). Смотреть их можно прямо на `app2` командой `docker logs -f whoami`.
- **Системные логи ОС:** пишутся в `journald` (лимит 200 МБ / 7 дней) и одновременно пересылаются через `rsyslog` по `UDP 514` на `monitoring` (`10.10.30.12`), где сохраняются в `/var/log/remote/10.10.20.12.log`, а потом забираются Alloy в Loki (`job="syslog"`).
- **Метрики хоста:** `prometheus-node-exporter` отдаёт метрики на `TCP 9100`, их раз в 15 секунд забирает `VictoriaMetrics` с метками `job="node_exporter"`, `host="app2"`. Графики выводятся в Grafana на дашбордах `Lab Overview` и `Node Exporter Full`.

### 5.2. Запрос администратора к Grafana (`monitoring`)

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

### 5.3. Сбор метрик и логов (`monitoring`)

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
## 6. Как проверяется работа `app2`

### Автотест Terraform (`terraform/tests/test_environment.tftest.hcl`)

Тест `cloud_init_ssh_keys` рендерит `cloud-init/app2.yaml.tftpl` с mock-провайдером и проверяет, что в конфиг попали переданные SSH-ключи и пакет `prometheus-node-exporter`. Отдельно проверяется наличие `app2` в `module.compute`.

### Smoke-тесты стенда (`tests/check.sh`)

Проверки, которые относятся к `app2`:

- `check_whoami_http` — запрос `https://<DOMAIN>/whoami?trace=<TRACE_ID>` возвращает `RemoteAddr` или `X-Forwarded-For`;
- `check_redirects` — `http://<DOMAIN>/` и `https://<DOMAIN>/` редиректят на `https://<DOMAIN>/whoami`;
- `check_port_closed 8081` — прямой доступ к порту `8081` снаружи закрыт;
- `check_whoami_container` — через бастион (`ProxyJump`) проверяется, что в `docker ps` есть контейнер `whoami`;
- `check_app2_logs` — в последних 100 строках `docker logs whoami` находится метка `trace=<TRACE_ID>` из тестового HTTP-запроса;
- `check_monitoring_metrics` — при `CHECK_MONITORING=1` проверяется, что в VictoriaMetrics есть активная цель `node_exporter(app2)` со значением `up == 1`.

### Ручная проверка на сервере

Подключение к `app2` через бастион:

```bash
ssh -J ops@<UGW_PUBLIC_IP>:2222 ops@10.10.20.12
```

Внутри ВМ:

```bash
# Статус контейнера
docker ps

# Логи запросов к whoami
docker logs --tail 50 -f whoami

# Проверка ответа локально
curl -s http://127.0.0.1:8081

# Статус экспортера и пересылки логов
systemctl status prometheus-node-exporter rsyslog
```

## 7. Что стоит иметь в виду

- **В Loki попадают только системные логи `app2`, а не HTTP-запросы к `whoami`.** Docker на `app2` использует драйвер `json-file`, поэтому вывод контейнера остаётся в `docker logs whoami` и через `rsyslog` не отправляется.
- **Обновление версии `whoami` выполняется вручную.** Тег `v1.11.0` закреплён в `cloud-init/app2.yaml.tftpl`. Изменение шаблона `user_data` (в том числе добавление или удаление SSH-ключей в `keys/*.pub`) в Terraform может привести к пересозданию ВМ — перед `terraform apply` стоит смотреть `terraform plan`.
- **Установка пакетов идёт раньше цикла ожидания сети.** В `cloud-init` секция `packages` выполняется до `runcmd`. Сейчас это закрывается тем, что `app2` создаётся только после `ugw_bootstrap`, когда NAT на шлюзе уже работает. Но если шлюз временно не пропускает трафик при самом первом старте ВМ, `apt` может не успеть поставить `docker.io`.
