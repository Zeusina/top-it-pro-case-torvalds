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
