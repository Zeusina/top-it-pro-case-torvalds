# UML-диаграммы стенда

Диаграммы описывают тестовый стенд из `terraform/environments/test`: шлюз `ugw` (UserGate NGFW), две защищаемые VM в сети `dmz` (`app1`, `app2`), бастион и VM `monitoring` в сети `mgmt`.

Диаграммы написаны в Mermaid и отображаются в GitHub и в IDE с поддержкой Mermaid. В Mermaid нет отдельных типов диаграмм компонентов и развёртывания, поэтому они нарисованы блок-схемами с UML-стереотипами в подписях: «component», «VM», «container», «artifact» и т. д. Диаграммы последовательности — стандартные.

| Раздел | Что показывает |
|---|---|
| [1. Диаграммы компонентов](#1-диаграммы-компонентов) | Из каких частей состоит стенд и как они связаны |
| [2. Диаграмма развёртывания](#2-диаграмма-развёртывания) | Где что запущено: облако, сети, VM, контейнеры, рабочая станция |
| [3. Диаграммы последовательности](#3-диаграммы-последовательности) | Путь запроса к каждому приложению и служебные потоки |

## 1. Диаграммы компонентов

### 1.1. Компоненты работающего стенда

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

### 1.2. Компоненты развёртывания (IaC)

```mermaid
flowchart TB
    subgraph REPO["«component» Репозиторий проекта"]
        direction TB
        ROOT["terraform/<br/>main.tf, variables.tf, providers.tf"]
        MODNET["modules/network<br/>сеть и подсеть"]
        MODCMP["modules/compute<br/>диск, порты, VM"]
        PUBIP["public-ip/<br/>публичный порт WAN, отдельный state"]
        TPL["cloud-init/*.tftpl<br/>ugw, app1, app2, bastion, monitoring"]
        BOOT["scripts/ugw-bootstrap.py"]
        RULES["scripts/ugw-rules.json<br/>firewall, NAT, reverse proxy"]
        TESTS["tests/<br/>terraform test, check.sh, test_ugw_bootstrap.py"]
    end

    subgraph CI["«component» GitHub Actions"]
        VAL["Terraform CI<br/>fmt, validate, test, plan"]
        CD["CD Deploy и CD Destroy<br/>ручной запуск"]
    end

    S3[("Object Storage ru-3<br/>state по workspace")]
    CLOUD["Selectel / OpenStack API"]
    UGWAPI["ugw: XML-RPC API<br/>HTTPS 4443"]

    ROOT --> MODNET
    ROOT --> MODCMP
    ROOT -->|"terraform_remote_state"| PUBIP
    ROOT -->|"templatefile"| TPL
    ROOT -->|"local-exec после создания ugw"| BOOT
    BOOT -->|"читает"| RULES

    ROOT <-->|"backend s3"| S3
    PUBIP <-->|"backend s3"| S3
    ROOT -->|"провайдеры openstack, selectel"| CLOUD
    PUBIP -->|"провайдер selectel"| CLOUD
    BOOT -->|"зоны, NAT, правила, сертификат, SNMP, syslog"| UGWAPI

    VAL -->|"проверяет"| ROOT
    VAL -->|"запускает"| TESTS
    CD -->|"plan и apply, destroy"| ROOT
```

## 2. Диаграмма развёртывания

Диаграмма показывает, где физически работает каждая часть: на рабочей станции или в CI, в облаке Selectel, на какой VM и в каком контейнере.

```mermaid
flowchart TB
    Client(["Клиент<br/>браузер"])
    Admin(["Администратор"])
    EXT["Внешние ресурсы<br/>пакеты apt, Docker Hub, GitHub, grafana.com"]

    subgraph WS["«device» Рабочая станция или runner GitHub Actions"]
        direction TB
        TF["«execution environment»<br/>Terraform 1.10 и выше"]
        PY["«execution environment»<br/>Python 3 и ugw-bootstrap.py"]
        ART["«artifact»<br/>cloud-init/*.tftpl, keys/*.pub, certs/*.pem"]
    end

    subgraph STORE["«cloud» Selectel Object Storage, регион ru-3"]
        S3[("Бакет torvalds-teraform-state<br/>case/terraform.tfstate<br/>case/public-ip/terraform.tfstate")]
    end

    subgraph CLOUD["«cloud» Selectel, зона ru-3b"]
        API["OpenStack и Selectel API"]
        WANP["Публичный порт WAN<br/>создан отдельной конфигурацией public-ip"]

        subgraph UGWVM["«VM» ugw, PRC20.4-8192, образ ngfw-sys"]
            UGWSW["UserGate NGFW 7.4.3<br/>reverse proxy, firewall, NAT, XML-RPC :4443"]
        end

        subgraph MGMT["«network» mgmt 10.10.30.0/24"]
            subgraph BAST["«VM» bastion 10.10.30.11<br/>Ubuntu 26.04, PRC20.2-2048"]
                SSHD["sshd"]
            end
            subgraph MONVM["«VM» monitoring 10.10.30.12<br/>Ubuntu 26.04, PRC20.2-2048"]
                direction TB
                RSM["rsyslog UDP 514"]
                subgraph DC["«execution environment» Docker Compose, /opt/monitoring"]
                    C1["«container» victoriametrics"]
                    C2["«container» loki"]
                    C3["«container» alloy"]
                    C4["«container» grafana"]
                    C5["«container» snmp-exporter"]
                end
            end
        end

        subgraph DMZ["«network» dmz 10.10.20.0/24"]
            subgraph A1["«VM» app1 10.10.20.11<br/>Ubuntu 26.04, PRC20.2-2048"]
                direction TB
                N1["nginx :80, :8082<br/>stub_status 127.0.0.1:8083"]
                D1["«systemd service»<br/>Linux-dash 127.0.0.1:8080"]
                E1["node-exporter :9100<br/>nginx-exporter :9113"]
            end
            subgraph A2["«VM» app2 10.10.20.12<br/>Ubuntu 26.04, PRC20.2-2048"]
                direction TB
                DK["«execution environment» Docker"]
                W2["«container» traefik/whoami:v1.11.0<br/>порт 8081"]
                E2["node-exporter :9100"]
            end
        end
    end

    Client -->|"HTTPS 443, HTTP 80"| WANP
    Admin -->|"HTTPS 443, SSH 2222"| WANP
    WANP --- UGWSW
    UGWSW ---|"интерфейс mgmt"| MGMT
    UGWSW ---|"интерфейс dmz"| DMZ
    UGWSW -.->|"SNAT: 80, 443, 53"| EXT

    ART --> TF
    TF -->|"state"| S3
    TF -->|"создаёт сети, порты, диски, VM"| API
    PY -->|"XML-RPC, HTTPS 4443 на публичный IP"| UGWSW
    TF -->|"local-exec"| PY

    DK --- W2
```

Пояснения:

- Все VM, кроме `ugw`, не имеют внешних адресов. Единственный публичный адрес принадлежит порту WAN у `ugw`.
- `ugw` — единственная VM с тремя интерфейсами: `mgmt`, `dmz` и `wan`. Их порядок задан в `network_order`, а MAC-адреса `mgmt` и `dmz` зафиксированы.
- Публичный порт создаётся отдельно (`terraform/public-ip`), поэтому `terraform destroy` стенда его не удаляет.
- Terraform создаёт `ugw`, затем запускает на рабочей станции `ugw-bootstrap.py` и только после его успешного завершения создаёт остальные VM.

## 3. Диаграммы последовательности

Во всех сценариях запрос из интернета обрабатывается в одном порядке: reverse proxy на `ugw` завершает TLS и выбирает правило по домену, пути и адресу клиента, затем межсетевой экран проверяет соединение до backend, и только после этого запрос доходит до приложения. Ответ возвращается по той же цепочке.

### 3.1. Публичный запрос к `whoami` (`app2`)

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

В ответе поля `RemoteAddr` и `X-Forwarded-For` показывают, что запрос пришёл через `ugw`, а не напрямую на сервер. Это проверяет `check_whoami_http` в `tests/check.sh`.

### 3.2. Запрос администратора к Linux-dash (`app1`)

Сервис доступен только с адресов из `admin_ips` и дополнительно защищён Basic Auth на `nginx`.

```mermaid
sequenceDiagram
    autonumber
    actor A as Администратор
    participant RP as ugw: reverse proxy
    participant FW as ugw: межсетевой экран
    participant NG as app1: nginx, порт 80
    participant LD as app1: Linux-dash, 127.0.0.1:8080
    participant M as monitoring

    A->>RP: GET https://DOMAIN/dash/, TCP 443
    alt адрес источника не входит в admin_ips
        Note over RP: Правило iac-linuxdash-https не подходит.<br/>Доступ к /dash/ не предоставляется,<br/>неизвестные пути получают 404
        RP-->>A: отказ
    else адрес входит в admin_ips
        Note over RP: Завершение TLS.<br/>Путь /dash переписывается на app1/dash
        RP->>FW: HTTP к 10.10.20.11:80
        Note over FW: Правило iac-inbound-linuxdash: источник из admin_ips,<br/>цель app1, порт 80
        FW->>NG: GET /dash/
        alt нет учётных данных
            NG-->>A: 401 Unauthorized, запрос логина и пароля
            A->>NG: повторный GET /dash/ с Authorization, тот же путь через ugw
        end
        Note over NG: Проверка Basic Auth по /etc/nginx/.dash-htpasswd
        NG->>LD: proxy_pass на http://127.0.0.1:8080/
        LD-->>NG: данные о системе app1
        NG-->>FW: 200 OK
        FW-->>RP: ответ
        RP-->>A: 200 OK по HTTPS
    end
    NG--)M: JSON-лог доступа, rsyslog UDP 514
```

### 3.3. Запрос администратора к Grafana (`monitoring`)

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

### 3.4. Редиректы: HTTP на HTTPS и корень домена на `/whoami`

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

### 3.5. SSH-доступ к внутренним VM через `bastion`

Администратор подключается к `app1`, `app2` или `monitoring` только через бастион. Ключ проверяется на бастионе и ещё раз на самой VM, вход по паролю отключён везде.

```mermaid
sequenceDiagram
    autonumber
    actor A as Администратор
    participant NAT as ugw: NAT
    participant FW as ugw: межсетевой экран
    participant B as bastion: sshd
    participant H as app1 или app2: sshd

    A->>NAT: ssh -J ops@PUBLIC_IP:2222 ops@10.10.20.11
    Note over NAT: DNAT iac-dnat-bastion: источник из admin_ips,<br/>порт 2222 на публичном адресе превращается в bastion:22
    NAT->>FW: соединение к 10.10.30.11:22, из WAN в MGMT
    Note over FW: Правило iac-inbound-ssh: источник из admin_ips,<br/>цель только bastion
    FW->>B: TCP 22
    B-->>A: проверка ключа пользователя ops
    A->>B: запрос туннеля direct-tcpip на 10.10.20.11:22
    Note over B: AllowTcpForwarding local.<br/>PermitOpen разрешает только app1:22, app2:22, monitoring:22
    B->>FW: соединение к app1:22, из MGMT в DMZ
    Note over FW: Правило iac-bastion-ssh: источник только bastion,<br/>цели app1 и app2, порт 22
    FW->>H: TCP 22
    H-->>A: проверка ключа ops, сквозной сеанс через бастион
```

### 3.6. Сбор метрик и логов (`monitoring`)

Это служебный поток без пользовательского запроса: данные собираются постоянно и затем читаются через Grafana (см. 3.3).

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