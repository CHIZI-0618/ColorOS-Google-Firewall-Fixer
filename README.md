# ColorOS-Google-Firewall-Fixer
清理 ColorOS 16 / RedMagic OS 中拦截 Google Play 商店和 Google Play 服务联网的 iptables 规则，使系统正常访问 Google 系服务。

## 功能说明
- **开机分阶段清理**：开机完成后分别在 15s、60s、120s 自动清理 IPv4 / IPv6 对应链（`fw_INPUT`、`fw_OUTPUT`、`fw_OUTPUT_oplus_dns`、`zte_fw_gms`）中的拦截规则，避免单次等待扑空。
- **切网自动复清**：基于系统自带 `inotifyd`（或 Magisk / KernelSU / APatch 内置 BusyBox `inotifyd`）监听 `/data/misc/net` 变更，在 Wi-Fi 与移动数据切换等网络变化后自动防抖并延迟复查清理，静默运行不刷日志。
- **手动触发**：支持在 Magisk / KernelSU / APatch 管理器中通过模块 Action 按钮立即执行一次手动清理。
- **规则保护与并发加固**：调用 `iptables` / `ip6tables` 时使用 `-w 10` 等待锁并加互斥锁，防止与 `netd` 或代理模块并发修改冲突；清理 IPv6 `fw_OUTPUT` 时自动保留 Android 原生 `!lo ::1` 防回环泄漏规则。
