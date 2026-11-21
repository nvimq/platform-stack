# Учебник по репозиторию platform-stack

Это личный конспект: что здесь сделано, зачем, как это работает простыми словами и
как об этом рассказывать на собеседовании. Читать по разделам, параллельно открывая файлы.

**Честная позиция для интервью.** Проект личный, начат в ноябре 2026. Пользователей в
продакшене нет. Linux/Kubernetes-часть реально запускается (kind, Docker, Molecule).
Windows-часть (роли Ansible, Hyper-V, IIS, модуль PowerShell на реальном хосте) проверена
только статически: линтеры, syntax-check, Pester-тесты с моками. Так и говорить: «спроектировал
и покрыл тестами, на живом Windows-хосте не гонял — вот что бы проверил первым делом».

---

## 1. GitLab CI/CD components

**Что это.** Раньше общий CI делали через `include: project/file.yml` + `extends`. Минусы:
нет контракта (какие переменные нужны — непонятно), всё через глобальные переменные,
версионирование слабое. **CI/CD components** — это шаблоны с типизированным заголовком:

```yaml
spec:
  inputs:
    environment: {}                      # обязательный input
    when: { default: on_success, options: [on_success, manual] }
---
deploy:
  script: helm upgrade ... --namespace $[[ inputs.namespace ]]
```

`$[[ inputs.x ]]` подставляется **при создании пайплайна** (не в рантайме, в отличие от
`$VAR`). GitLab проверяет типы (`string/boolean/number/array`) и `options`. Компоненты
публикуются в CI/CD Catalog и подключаются с версией: `component: host/group/proj/name@1.2.0`.

**Что здесь интересного:**
- `docker-build` — **rootless BuildKit без DinD**. DinD требует `privileged: true` на раннере
  = по сути root на ноде. BuildKit в rootless-режиме работает в обычном контейнере;
  флаг `--oci-worker-no-process-sandbox` отключает только вложенный PID namespace.
  Кэш слоёв в registry (`--export-cache type=registry,mode=max`) — любой раннер его переиспользует.
- `helm-deploy` — `--wait` ждёт готовности подов; при ошибке — диагностика (`get pods`,
  `events`) и `helm rollback` на прошлую ревизию. `resource_group` гарантирует, что два
  пайплайна не деплоят один релиз одновременно (иначе «another operation is in progress»
  или откат чужого изменения). Ещё он пушит событие деплоя в VictoriaMetrics → DORA-дашборд.
- `review-app` — окружение на каждый MR: `environment.url`, `on_stop` (джоба удаления),
  `auto_stop_in` (чтобы забытые стенды не жили вечно).
- `terraform` — plan на MR сохраняется артефактом, apply применяет **именно этот план**
  (если state изменился — apply упадёт, это правильно). Креды в облако — через **OIDC**:
  GitLab выдаёт джобе JWT (`id_tokens`), AWS меняет его на временные креды роли
  (`AssumeRoleWithWebIdentity`). Нет долгоживущих ключей в CI-переменных.
- `security-scan` — Trivy по образу (отчёт в формате GitLab + «гейт» по severity),
  Gitleaks только по коммитам MR (быстро и без старого шума).

**Валидация.** `glab ci lint` требует живой GitLab. Поэтому написан `validate_ci.py`:
подставляет inputs, проверяет типы, объявленные/неиспользуемые inputs, stages, needs,
extends, on_stop. Он реально поймал баг: пустой input без кавычек превращался в YAML `null`
в `variables:`, а GitLab такое отвергает.

**На интервью:** «Сделал каталог компонентов вместо копипасты YAML: контракт через inputs,
версии, rootless-сборка без privileged, деплой с автооткатом и сериализацией через
resource_group, OIDC вместо статических ключей. Для legacy .NET Framework — Windows runner
и rolling-деплой в IIS по WinRM с health-check и откатом».

---

## 2. Helmfile

**Проблема:** 7 helm-релизов, у каждого values, порядок установки, разные окружения.
`helm install` руками — не воспроизводимо. **Helmfile** — декларативный файл «какие релизы,
какие версии чартов, какие values, в каком окружении».

- `environments:` — `local` и `prod`, у каждого свой файл значений (`environments/*.yaml`).
- values-файлы — Go-шаблоны (`*.gotmpl`), берут значения окружения: `{{ .Values.vm.retention }}`.
- `needs:` задаёт порядок: например, `fluent-bit` ставится после `opensearch-bootstrap`,
  чтобы ISM-политика и шаблон индекса существовали до первого индекса.
- `helmfile template` рендерит всё в YAML без кластера → `kubeconform` проверяет схемы
  (для CRD — каталог схем datree). Так prod-конфиг проверяется в CI, хотя prod-кластера нет.
- `helmfile diff` (плагин helm-diff) показывает, что изменится, `helmfile apply` = diff + sync.

**На интервью:** «Helmfile — это GitOps-lite: всё состояние мониторинга в git, окружения
отличаются только values. В CI — lint + template + kubeconform для обоих окружений».

---

## 3. VictoriaMetrics vs Prometheus

Prometheus — один процесс: scrape + TSDB + rules + API. Масштабируется плохо (вертикально,
федерация, Thanos/Cortex/Mimir сбоку). **VictoriaMetrics** совместим по протоколу (PromQL →
MetricsQL, remote_write, те же exporters), но разделён на компоненты:

| Компонент | Роль |
|---|---|
| **vmagent** | скрейпит цели, ремапит, пишет remote_write; **буферизует на диск**, если хранилище недоступно |
| **vminsert** | принимает данные, шардирует по vmstorage |
| **vmstorage** | хранит (сильное сжатие, меньше RAM, чем у Prometheus) |
| **vmselect** | выполняет запросы (Grafana ходит сюда) |
| **vmalert** | вычисляет recording/alerting rules, шлёт в Alertmanager |
| **VM operator** | CRD: `VMRule`, `VMServiceScrape`, `VMPodScrape`, `VMStaticScrape` (аналог prometheus-operator) |

Почему выбирают: меньше ресурсов, горизонтальное масштабирование, долгий retention дёшево,
`replicationFactor` для HA. Здесь даже локально стоит **VMCluster**, чтобы топология совпадала с prod.

**Полезно знать:** `vm_persistentqueue_bytes_pending` — сколько vmagent держит на диске;
рост = хранилище не успевает. `vmagent_remotewrite_packets_dropped_total` > 0 = дыры в метриках
(см. runbook `vmagent-dropping-samples`). Импорт событий: `POST /api/v1/import/prometheus` —
так CI пушит события деплоя.

**На интервью:** «VM — тот же Prometheus-протокол, но разделён на ingestion/storage/query,
что даёт горизонтальное масштабирование и дешёвое хранение. Правила храню как VMRule в
чарте, деплою как код».

---

## 4. OpenSearch, ISM и Fluent Bit

**OpenSearch** — форк Elasticsearch 7.10 (после смены лицензии Elastic), плюс Dashboards
(форк Kibana). Термины: *индекс* (≈ таблица), *шард* (кусок индекса = отдельный Lucene),
*реплика* (копия шарда на другой ноде). Статус кластера: **green** — всё распределено,
**yellow** — нет реплик (на одной ноде это норма), **red** — нет какого-то primary-шарда
→ данные недоступны (runbook `opensearch-red`).

**Fluent Bit** — лёгкий шиппер (C, ~десятки МБ RAM). Пайплайн: `INPUT` (tail логов контейнеров,
journald, Windows Event Log через `winevtlog`) → `FILTER` (kubernetes-метаданные, nest/modify)
→ `OUTPUT` (opensearch). `storage.type filesystem` — буфер на диске: если OpenSearch лежит,
логи не теряются, пока буфер не переполнится.

**Индексы по дням** (`logs-k8s-2026.11.21`) — удобно удалять старое целиком.
**Index template** задаёт маппинг (строки как `keyword`, чтобы не было «mapping explosion»)
и число шардов/реплик для всех `logs-*`.

**ISM (Index State Management)** — автоматизация жизненного цикла индекса (аналог ILM у
Elastic). Политика здесь: `hot` → через N дней → `delete`. `ism_template` автоматически
прикрепляет политику к каждому новому индексу по шаблону имени — не нужно никого помнить.
Bootstrap-джоба (`charts/opensearch-bootstrap`) идемпотентно делает PUT шаблона и политики
(при обновлении политики нужны `if_seq_no`/`if_primary_term` — оптимистичная блокировка).

**На интервью:** «Логи: Fluent Bit DaemonSet с дисковым буфером → OpenSearch, дневные индексы,
retention через ISM с ism_template, маппинг через index template. Для Windows — тот же
Fluent Bit с winevtlog, ставится ролью Ansible».

---

## 5. SLO и burn rate — математика

- **SLI** — измеримая доля хороших событий: `1 - (5xx / все запросы)`.
- **SLO** — цель: 99.9% за 30 дней.
- **Error budget** — `1 - 0.999 = 0.1%` запросов могут упасть. За 30 дней это ≈ 43 минуты
  полного простоя.
- **Burn rate** = текущая доля ошибок / бюджет. Burn rate 1 → бюджет кончится ровно за 30 дней.
  Burn rate 14.4 → за 30/14.4 ≈ 2 дня.

Почему не просто «ошибок > 1%»: такой алерт либо шумит на коротких всплесках, либо поздно
замечает медленную утечку. **Multi-window multi-burn-rate** (SRE Workbook, гл. 5):

| Severity | Длинное окно | Короткое окно | Burn rate | Съедено бюджета |
|---|---|---|---|---|
| page | 1h | 5m | 14.4 | 2% за час |
| page | 6h | 30m | 6 | 5% за 6 часов |
| ticket | 1d | 2h | 3 | 10% за сутки |
| ticket | 3d | 6h | 1 | 10% за 3 дня |

Откуда 14.4: хотим будить, если за 1 час сгорело 2% месячного бюджета:
`0.02 × 30 дней × 24 ч / 1 ч = 14.4`. Аналогично `0.05 × 720 / 6 = 6`.

Зачем **два окна**: длинное доказывает, что проблема значимая; короткое — что она
**всё ещё идёт**. Без короткого окна алерт горел бы ещё час после починки.

Реализация: recording rules `slo:sli_error:ratio_rate{5m,30m,1h,2h,6h,1d,3d,30d}` (считаются
один раз, алерты дешёвые), алерты сравнивают с `14.4 * (1 - objective)`. Шаблон в
`vmrule-slo.yaml` генерирует всё из списка SLO в values — новое SLO = 4 строки. Пример
двух SLO: kube-apiserver (реальные данные даже в kind) и .NET 8 сервис через метрику
OpenTelemetry `http_server_request_duration_seconds_count`.

**На интервью:** нарисовать таблицу, объяснить 14.4 и зачем короткое окно. Это частый вопрос.

---

## 6. Ansible: идемпотентность и WinRM

**Идемпотентность** — повторный прогон ничего не меняет и показывает `changed=0`. Это не
«хорошо бы», это способ доверять автоматизации: если второй прогон показывает changed,
значит роль что-то ломает или врёт. Molecule проверяет это шагом `idempotence`.

Приёмы в коде:
- модули вместо `shell` (`user`, `template`, `deb822_repository`, `systemd_service`);
- `validate:` у template — `sshd -t -f %s`, `visudo -cf %s`: битый конфиг не попадёт на диск
  (иначе можно потерять SSH к серверу);
- handlers — рестарт сервиса только если конфиг реально изменился;
- `command` + `changed_when: false` для проверок;
- в PowerShell-задачах (`win_powershell`) скрипт сам выставляет `$Ansible.Changed` только
  при реальном изменении (пример — WinRM listener пересоздаётся, только если thumbprint другой).

**Windows и WinRM.** На Windows Ansible не использует SSH (хотя OpenSSH уже возможен) —
стандарт **WinRM** (WS-Management поверх HTTP/HTTPS, порты 5985/5986). Модули выполняются
как PowerShell на целевом хосте. Важное:
- **HTTPS (5986)** и проверка сертификата; HTTP + Basic — только для лабы.
- Транспорт: **Kerberos** в домене (нет передачи хэшей, нет TrustedHosts), NTLM — fallback,
  CredSSP — избегать (делегирует креды; роль его выключает).
- group_vars: `ansible_connection: winrm`, `ansible_winrm_transport: kerberos`,
  `ansible_winrm_server_cert_validation: validate`.
- Коллекции: `ansible.windows` (базовые `win_*`), `community.windows`, `microsoft.iis`
  (`website`, `web_app_pool`), `microsoft.hyperv` (`hv_vswitch`, `hv_vm`, `hv_vhd`).

**Роли:** `linux_baseline` (пользователи с exclusive ключами — offboarding = удалить из списка;
SSH hardening через drop-in `00-` — первый match выигрывает у cloud-init; chrony;
unattended-upgrades только security; node_exporter как systemd unit с hardening; Fluent Bit).
`windows_baseline` (WinRM HTTPS, windows_exporter MSI, политика Windows Update через те же
ключи реестра, что GPO, Fluent Bit как служба, модуль PlatformOps + задача планировщика,
пишущая статус здоровья в textfile-коллектор). `iis_site` (версионированные папки релизов,
app pool без idle timeout, ежедневный recycle по расписанию, health-check, чистка старых
релизов). `hyperv_host` (роль Hyper-V + ребут, vSwitch с SET, VM из golden VHDX через
differencing-диск).

`serial: 25%` / `serial: 1` + `max_fail_percentage: 0` — раскатка батчами: сломанное
изменение не уронит всех сразу.

**На интервью:** «Идемпотентность проверяю Molecule; для Windows — WinRM по HTTPS с Kerberos,
идемпотентный PowerShell через $Ansible.Changed, раскатка батчами».

---

## 7. Terraform: state, модули, тесты

**State** — файл соответствия «ресурс в коде ↔ объект в облаке». Без него Terraform не знает,
что уже создано. Правила: хранить удалённо (S3, GitLab HTTP backend), **блокировать**
(два `apply` одновременно = порча state), шифровать (там бывают секреты).
С Terraform 1.10+ в S3 есть **`use_lockfile = true`** — блокировка через lock-объект в самом
бакете, DynamoDB больше не нужна. GitLab-managed state тоже умеет lock.

**Модули** — переиспользуемые блоки с входами/выходами. Здесь:
- `k8s-team-namespace` — namespace + ResourceQuota + **LimitRange** (без него квота отвергает
  поды без requests) + RoleBinding на группы IdP + default-deny NetworkPolicy + опциональный
  egress-контроль. Pod Security: `restricted` для prod.
- `aws-network` — VPC, публичные/приватные подсети в 2–3 AZ, NAT (`none`/`single`/`per_az`
  — компромисс цена/отказоустойчивость), S3 gateway endpoint (трафик к S3/ECR не через NAT),
  flow logs.
- `hyperv-vm` — провайдер taliesins/hyperv (по WinRM), differencing-диск от golden image.
  Только `validate`.

**Тесты** (`terraform test`, файлы `*.tftest.hcl`): `run` блоки с `command = plan`/`apply` и
`assert`. **`mock_provider`** подменяет провайдера — ни облака, ни кластера не нужно,
тесты идут секунды. `expect_failures` проверяет, что validation отвергает плохой ввод.
Нюанс, найденный на практике: mock генерирует случайные строки для computed-атрибутов,
а AWS-провайдер при apply валидирует ARN → пришлось задать `mock_resource` с корректными ARN.

**`moved`** — переименовал ресурс/модуль (например, перешёл на `for_each`) → Terraform
переносит адрес в state вместо destroy/create. **`import` блок** — взять под управление
существующий ресурс декларативно, с превью в plan.

**На интервью:** «State удалённый с блокировкой, в 1.10+ S3 use_lockfile. Модули покрыты
terraform test с mock_provider. Рефакторинг без пересоздания — moved, адопция — import блоки».

---

## 8. Hyper-V в сравнении с Proxmox / VMware

| Понятие | Hyper-V | Proxmox | VMware vSphere |
|---|---|---|---|
| Гипервизор | Type-1, Windows становится «root partition» | KVM в Linux | ESXi |
| Управление | Hyper-V Manager, PowerShell `Hyper-V`, SCVMM, WAC | веб-UI, `qm`, API | vCenter, PowerCLI |
| Диски | VHDX (fixed/dynamic/**differencing**) | qcow2/raw, LVM, ZFS, Ceph | VMDK |
| Снапшоты | checkpoints (`.avhdx`), Production = VSS-consistent | snapshots | snapshots |
| Сеть | vSwitch External/Internal/Private, **SET** (team в свитче), VLAN на vNIC | Linux bridge / OVS | vSwitch / dvSwitch |
| HA | Failover Cluster + CSV, Live Migration | Proxmox HA + Ceph | vSphere HA, vMotion |
| Конкуренция CPU | **CPU wait time per dispatch** | `%steal` в гостях | **CPU Ready** |

Ключевые вещи для поддержки:
- Счётчик «% Processor Time» на хосте показывает только root partition, не гостей.
  Реальная загрузка — `Hyper-V Hypervisor Logical Processor\% Total Run Time`
  (в windows_exporter — `windows_hyperv_hypervisor_logical_processor_total_run_time_seconds_total`).
  На это сделан алерт `HyperVHostHighCpu` и runbook.
- Забытые checkpoints растут и съедают диск, снижают производительность — `Get-HyperVInventory`
  показывает `CheckpointCount` и самый старый.
- Golden image + differencing disk: быстро и экономно, но родительский VHDX нельзя менять,
  пока у него есть дети.
- Dynamic Memory — не для SQL Server.

**На интервью:** «Концепции те же, что в Proxmox: гипервизор, виртуальные свитчи с VLAN,
диски-образы, снапшоты, HA-кластер. Отличия в инструментах (PowerShell, Failover Cluster)
и в мониторинге CPU — у Hyper-V смотрю hypervisor counters и CPU wait, аналог CPU Ready».

---

## 9. PowerShell: конвейер объектов

В bash по пайпу идёт **текст** → парсим `awk`/`grep`/`cut`. В PowerShell идут **объекты .NET**
с типизированными свойствами:

```powershell
Get-Service | Where-Object Status -eq 'Stopped' | Select-Object Name, StartType
Get-HostHealth -ComputerName hv01, hv02 | Where-Object Status -ne 'OK' | ConvertTo-Json -Depth 4
```

Ничего не парсится — фильтр по свойству, вывод в JSON/CSV/таблицу одной командой.

Приёмы в модуле **PlatformOps**:
- **Advanced functions**: `[CmdletBinding()]`, `param()` с валидацией (`ValidateRange`,
  `ValidatePattern`), приём из пайпа (`ValueFromPipeline`), блок `process {}` — функция
  обрабатывает объекты по одному.
- **`SupportsShouldProcess`** → бесплатные `-WhatIf` и `-Confirm`: `Restart-UnhealthyService
  -Name W3SVC -WhatIf` покажет, что сделал бы. Обязательно для всего, что меняет систему.
- Возвращаем `[pscustomobject]` с `PSTypeName` — объект можно дальше фильтровать/экспортировать.
- Ошибки: `Write-Error` (non-terminating — обработка списка хостов продолжается) vs `throw`
  (terminating). `-ErrorAction Stop` чтобы поймать в `try/catch`.
- Remoting: `Invoke-Command -ComputerName` / `New-PSSession -UseSSL` — тот же WinRM, что
  у Ansible. `$using:var` передаёт локальную переменную в удалённый скрипт-блок.
- CIM (`Get-CimInstance Win32_OperatingSystem`) — современная замена WMI, работает по WinRM.

**Pester** — тестовый фреймворк. `Mock Get-CimInstance { ... } -ModuleName PlatformOps`
подменяет командлет внутри модуля, `Should -Invoke` проверяет вызовы. Так Windows-логику
можно тестировать на macOS: для отсутствующих командлетов в тестах создаются заглушки,
которые сразу мокаются. **PSScriptAnalyzer** — линтер (как ShellCheck/golangci-lint),
включая проверку совместимости синтаксиса с Windows PowerShell 5.1.

**На интервью:** «Пишу модули с advanced functions, WhatIf, пайплайн объектов; тесты на
Pester с моками, PSScriptAnalyzer в CI. Например, Restart-UnhealthyService — ретраи,
health-check scriptblock, WhatIf; Test-Endpoint — HTTP-код + дни до истечения TLS».

---

## 10. Как это всё связано (история для собеседования, 2 минуты)

1. Разработчик открывает MR → компоненты: тесты (Go/.NET), сборка образа rootless BuildKit,
   Trivy + Gitleaks, review-app с URL.
2. Merge → деплой в staging (`helm-deploy`, wait, автооткат), событие деплоя → VictoriaMetrics.
3. Prod — кнопка (manual), сериализовано через `resource_group`.
4. Legacy .NET Framework — собирается на Windows runner, раскатывается на IIS по WinRM
   по одному хосту с health-check и откатом.
5. Хосты (Linux/Windows/Hyper-V) настраиваются Ansible: экспортеры метрик + Fluent Bit.
6. Метрики → vmagent → VMCluster; правила (SLO burn rate, диски, сертификаты, RabbitMQ,
   PostgreSQL, Hyper-V) в vmalert → Alertmanager. Логи → Fluent Bit → OpenSearch с ISM.
7. У каждого пейджингового алерта есть runbook.
8. Инфраструктура (namespaces команд, AWS сеть, VM на Hyper-V) — Terraform с тестами,
   plan на MR, apply на main через OIDC.

---

## Ограничения и что дальше

- Windows-роли, Hyper-V модуль/роль, IIS-деплой и PlatformOps на реальном хосте **не запускались**
  — только lint/syntax/Pester с моками. Первым делом проверил бы на Windows Server 2022 VM:
  WinRM listener, установку windows_exporter (`creates_version`), Fluent Bit `winevtlog`.
- GitLab-пайплайны проверены офлайн-валидатором, не на GitLab-инстансе (`glab ci lint`
  нужен токен и инстанс).
- `prod`-значения Helmfile рендерятся и проходят kubeconform, но не деплоились; в `local`
  отключена безопасность OpenSearch.
- Нет blackbox_exporter/postgres_exporter/RabbitMQ в стенде — правила для них есть,
  данных в kind нет.
- Идеи развития: Argo CD вместо `helmfile sync` из CI; VictoriaLogs как альтернатива
  OpenSearch для логов; Go-утилита (например, экспортер DORA-событий из GitLab API).
