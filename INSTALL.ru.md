# Установка экспериментального форка nlbwmon


> **Подготовка RC:** ветка `release/v0.1.0-rc.1` содержит изменения формата временных меток (наносекунды) и идентификаторов событий. RC1 опубликован как предварительный релиз исходников. Ветка RC теперь собирает APK версии `0.1.0_rc1-r1`; готовые пакеты RC не опубликованы. Подробности: [CHANGELOG](CHANGELOG.md), [протокол](docs/FLOW_EXPORT.md), [версии](docs/VERSIONING.md).

[English](INSTALL.md) | **Русский**

> [!CAUTION]
> **Экспериментальная предварительная версия, не готовая для production.** Записи соединений могут теряться или содержать ошибки. Не используйте их для биллинга, нормативного контроля или аудита безопасности. Сохраните конфигурацию и базу учёта роутера; прежде чем устанавливать пакет на рабочее устройство, проверьте откат в лаборатории.

Форк заменяет **официальный пакет nlbwmon** экспериментальной сборкой. Обычный учёт трафика устройств сохраняется; добавляется необязательный экспорт JSONL-событий NEW/DESTROY. Сборщик Prometheus — отдельный компонент; приёмник событий реализован в Python-проекте [nlbwmon-aggregator](https://github.com/anideth/nlbwmon-aggregator).

## Быстрый маршрут: чистый OpenWrt → Grafana и OpenSearch

Выполняйте по порядку; подробности и ограничения приведены ниже.

1. Проверьте OpenWrt 25.12.6 и архитектуру, подготовьте резервную копию и способ восстановления. На ПК соберите APK командой `bash build-nlbwmon.sh --target filogic` (или `--target x86-64` для x86/64).
2. Настройте локальный deploy-конфиг по шаблону и запустите `bash deploy-nlbwmon.sh`. Выберите Check only, затем Deploy experimental package. LuCI необязателен; ручная установка описана ниже.
3. Настройте постоянную базу и буфер Netlink по разделу «Чистая установка и настройка учёта» ниже. Проверьте службу и `nlbw -c commit`. Экспорт пока выключен.
4. Установите независимый Prometheus-коллектор:

```sh
apk update && apk add prometheus-node-exporter-lua
mkdir -p /usr/lib/lua/prometheus-collectors && wget -O /usr/lib/lua/prometheus-collectors/nlbwmon.lua https://raw.githubusercontent.com/giuliomagnifico/openwrt-nlbwmon-prometheus-collector/main/nlbwmon.lua && /etc/init.d/prometheus-node-exporter-lua restart
grep -qxF '/usr/lib/lua/prometheus-collectors/nlbwmon.lua' /etc/sysupgrade.conf || echo '/usr/lib/lua/prometheus-collectors/nlbwmon.lua' >> /etc/sysupgrade.conf
```

Код загружается из изменяемой ветки стороннего проекта; для воспроизводимости проверьте и зафиксируйте ревизию. Настройте интерфейс прослушивания экспортера для доверенной сети мониторинга (UCI `prometheus-node-exporter-lua.main.listen_interface`), перезапустите службу и проверьте scrape с сервера мониторинга. Не открывайте метрики в Интернет. Проверка без вывода сетевых меток:

```sh
wget -qO- 'http://ROUTER_ADDRESS:9100/metrics?collect[]=nlbwmon' | grep '^# TYPE nlbwmon_'
```

Замените ROUTER_ADDRESS на фактический адрес. Настройте scrape Prometheus/VictoriaMetrics и Grafana по [инструкции](docs/ru/PROMETHEUS_GRAFANA.md).

5. Подготовьте [приёмник lifecycle-событий](https://github.com/anideth/nlbwmon-aggregator/blob/main/INSTALL.ru.md) и OpenSearch. Проверьте фактический адрес и порт (обычно TCP 5517). Для доверенной сети и осознанного экспорта без фильтра по conntrack mark используйте пример ниже; замените COLLECTOR_ADDRESS и при необходимости порт. Нулевая маска увеличивает потенциальный объём событий; при необходимости сохраняйте политику маркировки из раздела 4.

```sh
uci set nlbwmon.@flow_export[0].router_name="$(cat /proc/sys/kernel/hostname)" && uci set nlbwmon.@flow_export[0].tcp_host='COLLECTOR_ADDRESS' && uci set nlbwmon.@flow_export[0].tcp_port='5517' && uci set nlbwmon.@flow_export[0].mark='0x00000000' && uci set nlbwmon.@flow_export[0].mark_mask='0x00000000' && uci set nlbwmon.@flow_export[0].enabled='1' && uci commit nlbwmon
/etc/init.d/nlbwmon restart && /etc/init.d/nlbwmon status
netstat -nt | grep ':5517' | grep -c ESTABLISHED
```

TCP без шифрования и аутентификации; ограничьте доступ firewall. ESTABLISHED не доказывает доставку документов. Создайте контролируемое короткое соединение через роутер, проверьте документы по идентификатору роутера в OpenSearch и переход active → ended после DESTROY (с учётом таймаутов conntrack). Проверьте ошибки Netlink и очередь приёмника; не публикуйте сырые события.

6. Проверьте сохранение конфигурации, sysctl, базы и Lua-файла в резервной копии. Сохраните APK и резервные копии вне роутера.

**26 ноября 2026:** на физическом Filogic пользователь подтвердил чистую установку RC1, ручную установку LuCI, сохранение базы, поступление метрик и событий в OpenSearch при нулевой маске. Проверка lifecycle-переходов, длительной нагрузки, автоматической установки LuCI и отката последней редакцией скрипта ещё не завершена.


## 1. Проверка совместимости и подготовка

Текущая схема сборки рассчитана на **OpenWrt 25.12.6** для **x86/64** (лаборатория) и **mediatek/filogic** (ARM64). APK для одной архитектуры или версии нельзя устанавливать на другую. RC1 распространяется только в исходниках; готовых APK для роутеров нет.

Проверка роутера без изменений:

```sh
cat /etc/openwrt_release; apk list --installed nlbwmon; nlbw -c csv | head
```

Сохраните `/etc/config/nlbwmon`, базу учёта и сведения об установленном пакете. Для лабораторной VM лучше сделать snapshot, а для реального устройства иметь проверенный способ восстановления. **До** замены убедитесь, что исходный пакет доступен в репозиториях OpenWrt.

## 2. Сборка APK

На Linux x86-64 установите **SDK OpenWrt 25.12.6** (не ImageBuilder), соответствующий целевой архитектуре, с feed `packages` и `CONFIG_PACKAGE_nlbwmon=m`. Скрипт ожидает SDK в `~/projects/openwrt-sdk/` и чистую рабочую копию с зафиксированными коммитами в ветке `feature/beta2-timestamps-sequence` или `release/v0.1.0-rc.1`. Перед запуском просмотрите скрипт.

```sh
bash build-nlbwmon.sh --target x86-64
bash build-nlbwmon.sh --target filogic
```

Запускайте только команду для нужной платформы. Скрипт подготавливает исходники, настраивает рецепт SDK, добавляет **соответствующие форку UCI-конфигурацию и init-скрипт** и сохраняет APK, SHA256 и сведения о сборке в `~/projects/openwrt-packages/25.12.6/<target>/`. Сборка **не устанавливает** пакет на роутер.

Версия пакета RC — `0.1.0_rc1-r1`, она отличается от версии upstream. Проверяйте **архитектуру, метаданные APK и SHA256**, а не только имя файла. Подробности: [сборка и откат](docs/BUILD_AND_ROLLBACK.md).

## 3. Сначала установка в лаборатории

Интерактивный скрипт деплоя предназначен для проверки; **полный цикл установки и отката пока не подтверждён испытаниями**. Скопируйте шаблон, укажите свои параметры локально и не добавляйте файл в Git:

```sh
cp deploy-nlbwmon.conf.example deploy-nlbwmon.local.conf && vim deploy-nlbwmon.local.conf
bash deploy-nlbwmon.sh
```

Выберите правильную платформу и сначала **Check only** (только проверка). Также есть **Deploy experimental package** и **Roll back to official repository package**. Скрипт проверяет выпуск/архитектуру, создаёт локальную резервную копию и сверяет контрольную сумму переданного APK. **Автоматического отката при ошибке нет.** Резервная копия работающей базы не обязательно согласована.

После установки проверьте пакет, службу и обычный учёт:

```sh
apk list --installed nlbwmon; /etc/init.d/nlbwmon status; nlbw -c csv | head
```

Не заменяйте действующий `/etc/config/nlbwmon` целиком только ради секции экспорта. Проверьте соответствие установленных init-скрипта и конфигурации форку.

## 4. Необязательный экспорт соединений

Эталонный пример: [openwrt/files/nlbwmon.config](openwrt/files/nlbwmon.config). Изменяйте **существующий** файл командой `vim /etc/config/nlbwmon`. Не создавайте вторую секцию `flow_export`, если одна уже есть.

```uci
config flow_export
    option enabled '0'
    option router_name 'lab-router'
    option mark '0x40000000'
    option mark_mask '0x40000000'
    option max_flows '16384'
    option tcp_host ''
    option tcp_port ''
    option tcp_queue_size '1024'
    option tcp_reconnect_interval '5'
```

Это **пример с выключенным экспортом**, а не готовая политика для включения. Укажите адрес и порт действующего коллектора, затем включайте экспорт **только после подготовки приёмника**. Ненулевая `mark_mask` требует соответствующей политики маркировки conntrack: форк её не создаёт. Нулевая маска выбирает все значения и может резко увеличить объём событий. До изменения фильтра прочитайте [описание экспорта](docs/FLOW_EXPORT.md). Перезапускайте службу только после проверки конфигурации.

## 5. Установка принимающего коллектора

Для NEW/DESTROY в OpenSearch используйте **[INSTALL коллектора](https://github.com/anideth/nlbwmon-aggregator/blob/main/INSTALL.ru.md)** ([English](https://github.com/anideth/nlbwmon-aggregator/blob/main/INSTALL.md)) из соседнего проекта. Коллектор жизненного цикла обычно слушает **TCP 5517**; не путайте его со старым агрегатором Fluent Bit на **5515**. Перед настройкой `tcp_port` проверьте фактический порт приёмника.

TCP между роутером и коллектором **не шифруется, не аутентифицируется и не гарантирует доставку**. Используйте доверенную сеть с ограничениями firewall или защищённый туннель; не открывайте приёмник в Интернет. Перед использованием проверьте контролируемые события NEW/DESTROY в OpenSearch.

## 6. Откат и ограничения

Интерактивный скрипт может попытаться вернуть **официальный** пакет nlbwmon, но процедура понижения версии ещё не проверена. Храните исходный пакет и резервные копии. Сначала проверьте откат на лабораторной VM; не подменяйте рабочую базу старым снимком без необходимости.

Prometheus Lua collector **не входит** в APK. Его установка и особенности обновления прошивки: [Prometheus и резервирование](docs/PROMETHEUS_AND_BACKUP.md). Ограничения доставки и конфиденциальности: [limitations](docs/limitations.md).

**Условие публикации beta:** успешная чистая сборка, лабораторная установка, проверка NEW/DESTROY от роутера до OpenSearch, откат и аудит публикуемых данных.

## Результаты лабораторной проверки (18 ноября 2026 года)

- APK для OpenWrt 25.12.6 собраны для `x86_64` и `aarch64_cortex-a53`; SHA256 обоих пакетов проверены.
- **На тестовом роутере x86/64** установка `nlbwmon-0.1.0_alpha1-r1` завершилась успешно. Конфигурация сохранилась, сервис запустился, документы и метрики поступали.
- Откат на официальный `nlbwmon-2025.06.02~29236be6-r1` также прошёл успешно. Скрипт сам определил версию официального пакета и сохранил конфигурацию.
- После повторной установки alpha пользователь подтвердил возобновление поступления событий. Перед тестированием был выполнен backup VM в Proxmox Backup Server.
- **На дату этого теста не проверено:** установка и откат на физическом MediaTek Filogic, длительная стабильность, отсутствие потерь событий и восстановление VM из резервной копии.
- Скрипт `deploy-nlbwmon.sh` после экрана проверки цели запрашивает короткое подтверждение `DEPLOY` или `ROLLBACK`. Автоматического восстановления после ошибки нет.

Это результаты ограниченного лабораторного тестирования, а не подтверждение готовности к эксплуатации в production.

## 7. Метрики Prometheus и панель Grafana (параллельно с OpenSearch)

Экспорт событий соединений в OpenSearch **не отключает** стандартный учёт nlbwmon. Отдельный Lua-коллектор giuliomagnifico читает `nlbw -c csv` и отдаёт метрики `nlbwmon_rx_bytes`, `nlbwmon_tx_bytes`, `nlbwmon_connections` в `prometheus-node-exporter-lua`. Это **сторонняя зависимость**, не часть нашего APK.

[Установка Lua-коллектора, импорт нашего dashboard, выбор WAN interface и настройка datasource](docs/ru/PROMETHEUS_GRAFANA.md). [JSON-шаблон Grafana](grafana/openwrt-nlbwmon-dashboard.json) содержит нейтральный UID-заполнитель `PROMETHEUS_DATASOURCE_UID` — перед импортом замените его UID своего источника Prometheus/VictoriaMetrics. WAN-интерфейс выбирается из списка; по умолчанию `pppoe-wan`.


## Чистая установка и настройка учёта (RC1, 26 ноября 2026)

Подтверждена чистая установка на физическом MediaTek Filogic с OpenWrt 25.12.6. Предварительная проверка работает также на x86/64 с установленным RC1. Откат и обновление последней редакцией скрипта требуют повторного тестирования.

Скрипт поддерживает отсутствие установленного nlbwmon, сохраняет существующие данные (при их отсутствии записывает `no-router-data.txt`), проверяет SHA256 переданного APK и выполняет `apk add --simulate` до остановки службы. Обязательные зависимости устанавливаются APK автоматически. При чистой установке можно выбрать nlbwmon only или nlbwmon + LuCI; автоматический вариант LuCI ещё не испытан. Ручная установка проверена: сначала `apk add --simulate luci-app-nlbwmon`, затем, только если форк не заменяется, `apk add luci-app-nlbwmon`.

На роутере с постоянным накопителем и примерно 1 ГиБ RAM проверен следующий пример настройки (не универсальные значения). Перед сменой каталога сохраните старую базу, если нужна история; автоматического переноса нет. Проверьте свободное место и наличие постоянного overlay. Экспорт оставьте выключенным до настройки приёмника.

```sh
uci set nlbwmon.@flow_export[0].router_name="$(cat /proc/sys/kernel/hostname)" && uci commit nlbwmon
mkdir -p /etc/nlbwmon && uci set nlbwmon.@nlbwmon[0].database_directory='/etc/nlbwmon' && uci set nlbwmon.@nlbwmon[0].commit_interval='1h' && uci set nlbwmon.@nlbwmon[0].database_generations='12' && uci commit nlbwmon
sysctl net.core.rmem_max net.netfilter.nf_conntrack_count net.netfilter.nf_conntrack_max; free
```

Создайте `/etc/sysctl.d/90-nlbwmon.conf` через vim с содержимым `net.core.rmem_max = 4194304`. Если существующий лимит выше, не снижайте его.

```sh
sysctl -p /etc/sysctl.d/90-nlbwmon.conf
uci set nlbwmon.@nlbwmon[0].netlink_buffer_size='2097152' && uci commit nlbwmon
/etc/init.d/nlbwmon restart && /etc/init.d/nlbwmon status
nlbw -c csv | wc -l
nlbw -c commit && du -sh /etc/nlbwmon
```

Лимит сокета не резервирует память заранее. Размер буфера под нагрузкой ещё не подтверждён. При сохранении database_interval=1 и database_limit=10000 сохраняются до 12 месячных поколений, а не фиксированный объём в байтах. Контролируйте размер и износ накопителя. Проверьте сохранение sysctl, конфигурации и базы через sysupgrade -l и отдельную резервную копию. Lua-коллектор устанавливается отдельно по разделу Prometheus; метрики содержат конфиденциальные сетевые метки, не публикуйте необработанный вывод.
