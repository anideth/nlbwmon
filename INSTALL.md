# Installation — experimental nlbwmon fork


> **RC preparation:** branch `release/v0.1.0-rc.1` adds nanosecond timestamp fields and event identity/sequence metadata. The RC is **not published**; `v0.1.0-beta.1` remains the last published release. The RC branch now builds APK version `0.1.0_rc1-r1`; no RC binaries have been published. See [changelog](CHANGELOG.md), [wire protocol](docs/FLOW_EXPORT.md) and [versioning](docs/VERSIONING.md).

**English** | [Русский](INSTALL.ru.md)

> [!CAUTION]
> **Experimental prerelease, not production-ready.** Flow records may be lost or incorrect. Do not use them for billing, compliance or security auditing. Back up the router configuration and accounting database, and test rollback on a lab device before installing on a working router.

This fork replaces the **official nlbwmon package** with an experimental build. It retains standard per-device accounting and adds optional JSONL NEW/DESTROY flow export. The Prometheus collector is separate; the flow receiver is the Python [nlbwmon-aggregator](https://github.com/anideth/nlbwmon-aggregator) project.

## Quick path: clean OpenWrt → Grafana and OpenSearch

Follow these steps in order; detailed instructions and limitations follow.

1. Verify OpenWrt 25.12.6 and architecture, prepare backups and recovery. On the build PC run `bash build-nlbwmon.sh --target filogic` (or `--target x86-64` for x86/64).
2. Configure the local deploy configuration from the example and run `bash deploy-nlbwmon.sh`. Select Check only, then Deploy experimental package. LuCI is optional; manual installation is described below.
3. Configure persistent accounting and Netlink buffers using the fresh installation section below. Verify service status and `nlbw -c commit`. Leave flow export disabled.
4. Install the independent Prometheus collector:

```sh
apk update && apk add prometheus-node-exporter-lua
mkdir -p /usr/lib/lua/prometheus-collectors && wget -O /usr/lib/lua/prometheus-collectors/nlbwmon.lua https://raw.githubusercontent.com/giuliomagnifico/openwrt-nlbwmon-prometheus-collector/main/nlbwmon.lua && /etc/init.d/prometheus-node-exporter-lua restart
grep -qxF '/usr/lib/lua/prometheus-collectors/nlbwmon.lua' /etc/sysupgrade.conf || echo '/usr/lib/lua/prometheus-collectors/nlbwmon.lua' >> /etc/sysupgrade.conf
```

This downloads third-party code from a mutable branch; review and pin a revision for reproducibility. Configure the exporter listen interface for your trusted monitoring network (UCI `prometheus-node-exporter-lua.main.listen_interface`), restart and verify scraping from the monitoring server. Do not expose metrics to the Internet. Check metric types without printing client labels:

```sh
wget -qO- 'http://ROUTER_ADDRESS:9100/metrics?collect[]=nlbwmon' | grep '^# TYPE nlbwmon_'
```

Replace ROUTER_ADDRESS with the actual address. Configure Prometheus/VictoriaMetrics scraping and Grafana using the [monitoring guide](docs/PROMETHEUS_AND_BACKUP.md).

5. Prepare the [lifecycle receiver](https://github.com/anideth/nlbwmon-aggregator/blob/main/INSTALL.md) and OpenSearch. Verify its actual address and port (usually TCP 5517). For a trusted network and intentional export without conntrack mark filtering, use the example below, replacing COLLECTOR_ADDRESS and the port if necessary. A zero mask can increase event volume; retain a mark policy if filtering is required.

```sh
uci set nlbwmon.@flow_export[0].router_name="$(cat /proc/sys/kernel/hostname)" && uci set nlbwmon.@flow_export[0].tcp_host='COLLECTOR_ADDRESS' && uci set nlbwmon.@flow_export[0].tcp_port='5517' && uci set nlbwmon.@flow_export[0].mark='0x00000000' && uci set nlbwmon.@flow_export[0].mark_mask='0x00000000' && uci set nlbwmon.@flow_export[0].enabled='1' && uci commit nlbwmon
/etc/init.d/nlbwmon restart && /etc/init.d/nlbwmon status
netstat -nt | grep ':5517' | grep -c ESTABLISHED
```

TCP is unencrypted and unauthenticated; restrict access with firewall rules. ESTABLISHED does not prove document delivery. Generate a controlled short connection through the router, verify documents by router identifier in OpenSearch and the active → ended transition after DESTROY (allow for conntrack timeouts). Inspect Netlink errors and receiver queue; do not publish raw events.

6. Verify configuration, sysctl, accounting database and Lua file retention in backups. Store APKs and backups off-router.

**26 November 2026:** on physical Filogic the user confirmed fresh RC1 installation, manual LuCI installation, persistent database writes, metric delivery and OpenSearch event delivery with a zero mask. Lifecycle transition verification, sustained load, automatic LuCI installation and rollback using the latest script revision remain unverified.


## 1. Check compatibility and prepare

The current build workflow targets **OpenWrt 25.12.6** on **x86/64** (lab) and **mediatek/filogic** (ARM64). Do not install the same APK on another target or release. This beta is distributed as source only; no prebuilt APKs are provided for any router target.

On the router, inspect without changing anything:

```sh
cat /etc/openwrt_release; apk list --installed nlbwmon; nlbw -c csv | head
```

Back up `/etc/config/nlbwmon`, the accounting database, and package information. Prefer a VM snapshot for the lab and a tested recovery method for hardware. Confirm that the original package can be obtained from your OpenWrt repositories **before** replacing it.

## 2. Build the APK

On a Linux x86-64 build host, install the **matching OpenWrt 25.12.6 SDK** (not ImageBuilder) for the target, with the `packages` feed and `CONFIG_PACKAGE_nlbwmon=m`. The supplied builder expects the extracted SDK under `~/projects/openwrt-sdk/`, and a clean committed checkout on `feature/beta2-timestamps-sequence` or `release/v0.1.0-rc.1`. Review the script before running it.

```sh
bash build-nlbwmon.sh --target x86-64
bash build-nlbwmon.sh --target filogic
```

Run only the command for the desired target. The script stages the source, adjusts the SDK recipe, includes the fork's **matching UCI config and init script**, and writes the APK, SHA256 and build provenance under `~/projects/openwrt-packages/25.12.6/<target>/`. Building does **not** install anything on the router.

The RC candidate package version is `0.1.0_rc1-r1`, distinct from the upstream package version. Check the resulting APK's **architecture, package metadata and SHA256**, not only its filename. Full prerequisites and caveats: [build and rollback](docs/BUILD_AND_ROLLBACK.md).

## 3. Install on the lab router first

The interactive deployment script is provided for evaluation; **installation and rollback have not yet been validated end-to-end**. Copy the placeholder configuration, edit it locally, and keep it out of Git:

```sh
cp deploy-nlbwmon.conf.example deploy-nlbwmon.local.conf && vim deploy-nlbwmon.local.conf
bash deploy-nlbwmon.sh
```

Choose the correct platform and **Check only** first. The script also offers **Deploy experimental package** and **Roll back to official repository package**. It checks release/architecture, creates a local backup, and verifies the transferred APK checksum. It **does not automatically roll back** after failure. Do not assume it can restore a consistent live database.

After installation, verify the package, the running service, and unchanged accounting:

```sh
apk list --installed nlbwmon; /etc/init.d/nlbwmon status; nlbw -c csv | head
```

Do not overwrite a working `/etc/config/nlbwmon` merely to add the export section. Check that the installed init script and configuration match the fork.

## 4. Configure optional flow export

The reference example lives in [openwrt/files/nlbwmon.config](openwrt/files/nlbwmon.config); edit the **existing** router configuration using `vim /etc/config/nlbwmon`. Do not duplicate an existing `flow_export` section.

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

This is an **illustrative disabled configuration**, not a ready-to-enable policy. To export, configure the correct collector IP/port and enable it **only after the receiver is ready**. A nonzero `mark_mask` requires an appropriate conntrack marking policy; the fork does not create one. A zero mask matches all marks and may greatly increase event volume. Read [flow export configuration](docs/FLOW_EXPORT.md) before changing filters. Restart only after checking the live configuration.

## 5. Install the receiving collector

For individual NEW/DESTROY records in OpenSearch, follow the companion project's **[lifecycle collector INSTALL](https://github.com/anideth/nlbwmon-aggregator/blob/main/INSTALL.md)** ([Русский](https://github.com/anideth/nlbwmon-aggregator/blob/main/INSTALL.ru.md)). That repository is **not yet public**; these links will become accessible to others after its release. The lifecycle collector normally listens on **TCP 5517**; do not confuse it with the legacy Fluent Bit aggregator on **5515**. Confirm the actual configured listener before setting `tcp_port`.

Router-to-collector TCP is **plaintext, unauthenticated and best-effort**. Use a trusted network with firewall restrictions or a secure tunnel; never expose it openly to the Internet. Check controlled NEW/DESTROY events in OpenSearch before relying on the pipeline.

## 6. Rollback and limitations

The interactive script can attempt an explicit reinstall of the **official** nlbwmon package, but its downgrade procedure remains unverified. Keep the original package and backups available. Test rollback on the lab VM first; do not blindly replace a live database with an old snapshot.

The Prometheus Lua collector is **not included** in this APK. For its separate installation and firmware-upgrade precautions, see [Prometheus and backup](docs/PROMETHEUS_AND_BACKUP.md). For exporter delivery and privacy limitations, see [limitations](docs/limitations.md).

**Release gate:** do not publish an installable beta until clean build, lab installation, end-to-end NEW/DESTROY verification, rollback, and public-data audit are complete.

## 7. Concurrent Prometheus metrics and Grafana dashboard

OpenSearch connection export **does not disable** normal nlbwmon accounting. The independent Lua collector by giuliomagnifico reads `nlbw -c csv` and exposes `nlbwmon_rx_bytes`, `nlbwmon_tx_bytes`, and `nlbwmon_connections` through `prometheus-node-exporter-lua`. It is **third-party software**, not bundled in this APK.

See [collector installation, backup and Grafana import guide](docs/PROMETHEUS_AND_BACKUP.md). The [adapted Grafana dashboard JSON](grafana/openwrt-nlbwmon-dashboard.json) supports a `WAN interface` selector (default `pppoe-wan`). Replace `PROMETHEUS_DATASOURCE_UID` with your own Prometheus/VictoriaMetrics datasource UID before import.


## Fresh installation and accounting configuration (RC1, 26 November 2026)

Fresh deployment on physical MediaTek Filogic with OpenWrt 25.12.6 succeeded; read-only checks also succeeded on x86/64 with RC1 already installed. Upgrade and rollback using the latest script revision still need regression testing.

The script supports absent packages, backs up existing files (or records no-router-data.txt), verifies the transferred APK SHA256 and simulates the APK transaction before stopping the service. Required dependencies are resolved by APK. Fresh deployment offers optional LuCI; the automatic LuCI path remains untested. Manual LuCI installation succeeded: run `apk add --simulate luci-app-nlbwmon`, then `apk add luci-app-nlbwmon` only if the fork is not replaced.

The following example was tested on a router with persistent storage and about 1 GiB RAM. These are not universal defaults. Verify storage capacity; back up the previous database before changing directories if history matters. No automatic migration is performed. Keep flow export disabled until the receiver is ready.

```sh
uci set nlbwmon.@flow_export[0].router_name="$(cat /proc/sys/kernel/hostname)" && uci commit nlbwmon
mkdir -p /etc/nlbwmon && uci set nlbwmon.@nlbwmon[0].database_directory='/etc/nlbwmon' && uci set nlbwmon.@nlbwmon[0].commit_interval='1h' && uci set nlbwmon.@nlbwmon[0].database_generations='12' && uci commit nlbwmon
sysctl net.core.rmem_max net.netfilter.nf_conntrack_count net.netfilter.nf_conntrack_max; free
```

Create `/etc/sysctl.d/90-nlbwmon.conf` with `net.core.rmem_max = 4194304` using vim. Do not lower an existing higher limit.

```sh
sysctl -p /etc/sysctl.d/90-nlbwmon.conf
uci set nlbwmon.@nlbwmon[0].netlink_buffer_size='2097152' && uci commit nlbwmon
/etc/init.d/nlbwmon restart && /etc/init.d/nlbwmon status
nlbw -c csv | wc -l
nlbw -c commit && du -sh /etc/nlbwmon
```

The socket limit is not a preallocated memory reservation; buffer adequacy under load remains untested. With database_interval=1 and database_limit=10000, retain up to 12 monthly generations, not a fixed byte limit. Monitor storage size and wear. Verify sysupgrade retention and independently back up configuration and accounting data. Install the external Lua collector separately as described in the Prometheus guide. Do not publish raw metrics containing sensitive network labels.
