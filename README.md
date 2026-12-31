# 极路由 GO (HC5611) ImmortalWrt 固件 GitHub Actions 编译

为 **极路由 GO（型号 HiWiFi HC5611，MT7628AN，16MB 闪存 / 128MB 内存）** 编译精简版 **ImmortalWrt 24.10.7** 固件，预装：

- **easytier-mini**（官方 `EasyTier/easytier-mini` 预编译 `mipsel` 静态二进制 + 自制中文 LuCI 页面：`服务 -> EasyTier Mini`）
- **RustClash**（官方 `longwudf/rustclash` 预编译 `mipsel_24kc` `.ipk`：`服务 -> RustClash` 与独立面板）

使用官方 **ImmortalWrt ImageBuilder** 构建，GitHub Actions 约 **1～3 分钟**完成，并在流水线里自动做 **QEMU `24KEc` 指令模拟运行测试** 和 **rootfs 内部完整性断言**。

---

## 1. 默认网络与精简配置（重要）

本固件针对“**网线口接上级网络、WiFi 当内网用**”的便携场景做了默认配置：

| 项目 | 默认值 |
| --- | --- |
| **物理网口（eth0）** | 配置为 **WAN**（DHCP 客户端，插上级路由器 LAN 口自动获取 IP 联网） |
| **WiFi（内网 LAN）** | 开机默认开启，SSID：**`ImmortalWrt-GO`**，**开放无密码**（encryption `none`，无需密码直连） |
| **管理后台地址** | **`http://192.168.254.254`**（手机/电脑连上 `ImmortalWrt-GO` 后访问；故意避开上级常见的 `192.168.1.1` 防止网段冲突） |
| **root 密码** | 初始为空，进 `系统 -> 管理权` 设置（设置了 root 密码后 LuCI 登录密码同步为该密码） |

如果不喜欢默认 WiFi 密码或 IP，可在首次连入后通过 `网络 -> 无线` 和 `网络 -> 接口` 修改。

### 默认精简掉的组件
为 16MB 闪存留出更多可写空间，并只保留基础功能，默认移除了：
- **UPnP**（`miniupnpd` / `upnpd` / `luci-app-upnp` 等，同时在 `DISABLED_SERVICES` 禁用）
- **PPP/PPPoE**（`ppp`、`ppp-mod-pppoe`、`luci-proto-ppp`；物理口默认 DHCP，一般不需要拨号）
- **USB 内核模块**（`kmod-usb2`、`kmod-usb-ohci`、`kmod-usb-core`；如要用 USB 4G 网卡或手机共享网络，在 Action 参数里勾选 `include_usb` 即可加回）
- 网页终端 `ttyd` / `luci-app-ttyd`、LuCI 图形化 opkg 页面（**命令行 `opkg` 和 SSH `dropbear` 保留**，方便排错）
- `ddns` 等额外可选插件（默认本来没装，负数参数起防护作用）

保留的核心：WiFi（MT7603 + wpad）、防火墙 fw4/nftables（NAT 上网必需）、DHCP/DNS（dnsmasq）、SSH（dropbear）、LuCI 中文界面与防火墙中文包、`kmod-tun`、`ca-bundle`、`easytier-mini`、`rustclash`。

---

## 2. 上传到 GitHub 并编译

1. 在 GitHub 新建空仓库（默认仓库名 `hc5611-immortalwrt`），建议选 **Public**（公开仓库 Actions 免费）。
2. 把本目录所有文件（含 `.github`、`.gitattributes`）上传到仓库根目录（网页 `Upload files` 直接拖文件夹即可保留结构，或用 `git push`）。
3. `Settings -> Actions -> General` 里 **Workflow permissions** 设为 `Read and write permissions`（方便自动发布 Release）。
4. `Actions -> ImmortalWrt 极路由GO (HC5611) 固件编译 -> Run workflow`：
   - `immortalwrt_version`：默认 `24.10.7`
   - `easytier_mini_version`：默认 `latest`（也可填如 `v2.7.2`）
   - `rustclash_version`：默认 `latest`（也可填如 `v1.0.6`）
   - `include_ppp` / `include_usb`：默认 `false`（保持精简），需要时可勾选
   - `extra_packages`：额外包参数（如想加回 opkg 图形界面填 `luci-app-opkg`）
   - `publish_release`：默认 `true`，编译完自动发布到 **GitHub Releases**
5. 产物获取：
   - **Releases 页面**（推荐，免登录直接下载 `.bin`，永久有效）：仓库首页右侧 `Releases` -> 下载 `*-squashfs-sysupgrade.bin`。
   - 或 Action 运行页底部 **Artifacts**（含 `sha256sums.txt`、`build.log` 等，保存 30 天）。

### 流水线自动自检项
`scripts/build-firmware.sh` 会在编译中自动执行：
1. 从官方下载包并用 SHA256 校验 easytier-mini 与 rustclash。
2. 用 `qemu-mipsel -cpu 24KEc` 模拟 MT7628 内核运行两个二进制的 `-V` / `--version`。
3. `make image` 后检查未打包的根文件系统：二进制、UCI、init.d、LuCI JS 页面、menu/ACL JSON、`tun.ko` 内核模块、`/etc/rc.d` 自启软链接、`opkg` 数据库 `Package:` 记录是否齐全，任何一项缺失立即报错终止。

---

## 3. 刷机说明

HC5611 官方只有 **`squashfs-sysupgrade.bin`**（无 factory 镜像）。分区结构：`u-boot` / `factory`(无线校准与 MAC) / `firmware`（上限 15808 KiB）/ `oem` / `bdinfo`。**刷机切勿触碰 `u-boot`、`factory`、`bdinfo` 分区**。

- **当前已是 OpenWrt / ImmortalWrt**：
  - LuCI 进 `系统 -> 备份与升级 -> 刷写固件`，选 `.bin` 文件，建议**取消勾选“保留配置”**；或 SSH 执行：
    ```sh
    sysupgrade -n /tmp/固件文件名.bin
    ```
- **当前是原厂极路由固件**：
  - 有 Breed：进 Breed 恢复控制台直接刷入本 `sysupgrade.bin`。
  - 已开 ROOT/SSH：把固件传到 `/tmp` 后，确认 `cat /proc/mtd` 有 `firmware` 分区，再执行：
    ```sh
    cd /tmp
    mtd -r write 固件文件名.bin firmware
    ```

刷机后物理网线插上级路由器 LAN 口（会自动获取 IP 上网），电脑/手机搜索连接 WiFi **`ImmortalWrt-GO`**（**开放无密码**，无需输入密码直连），浏览器访问 **`http://192.168.254.254`**（网段 `192.168.254.0/24`，DHCP 自动分配地址）。root 初始密码为空。

---

## 4. 插件使用说明

### EasyTier Mini（LuCI：服务 -> EasyTier Mini）
- 默认 `enabled=0`（不自动联网），填好参数再启用：
  - `网络名称` / `网络密码`：与对方节点一致（支持 AES-GCM，与完整版 EasyTier 默认互通）。
  - `本机虚拟 IPv4`：如 `10.144.1.2`（留空自动分配，或勾 DHCP）。
  - `对端节点 (Peers)`：默认公共节点 `tcp://public.easytier.cn:11010`，也可换自建服务器。
  - `Web 配置服务器 URL`：可选，接入 EasyTier Web 托管（传 `--config-server`）。
- 常用命令：
  ```sh
  /etc/init.d/easytier-mini enable|disable|start|stop|restart
  logread -e easytier-mini
  ```
- mini 限制：只支持 TCP/UDP 隧道，不含 KCP/QUIC、MagicDNS、SOCKS5 等完整版附加功能。启动配置生成在 `/tmp/easytier-mini/config.toml`（不磨损闪存）。

### RustClash（LuCI：服务 -> RustClash）
- 默认随系统启动，面板地址 **`http://192.168.254.254:9090/`**（LAN 侧访问）。
- 独立面板登录：用户名 `admin`，密码在 SSH 里执行 `cat /etc/rustclash/admin.token` 查看；或在 LuCI `服务 -> RustClash` 点“使用 LuCI 身份进入面板”。
- `low_memory` 默认 `auto`（≤256MB 自动启用低内存模式）。订阅和规则保存在闪存 `/etc/rustclash`，建议用 `df -h /overlay` 关注剩余空间。
- 如果暂时不用：`/etc/init.d/rustclash stop && /etc/init.d/rustclash disable`。

> 两个插件一起跑在 MT7628（单核 575MHz MIPS、128MB 内存）上适合轻量场景：EasyTier 回家组网 + 简单分流可用，跑满百兆高强度加密代理会受 CPU 限制。

---

## 5. 本机 Ubuntu 手动测试构建

脚本本身可直接在 Ubuntu/Debian x86_64 上运行（GitHub 环境外也会自动校验 SHA256）：

```bash
sudo apt-get update
sudo apt-get install -y build-essential libncurses-dev gawk gettext libssl-dev \
  xsltproc rsync unzip zip python3 curl zstd file qemu-user binutils

sh scripts/build-firmware.sh
# 产物在当前目录 output/ 下
```

可通过环境变量自定义：`IW_VERSION=24.10.7 ET_MINI_VERSION=v2.7.2 RUSTCLASH_VERSION=v1.0.6 INCLUDE_USB=false sh scripts/build-firmware.sh`。
