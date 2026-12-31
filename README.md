# 极路由 GO (HC5611) ImmortalWrt 固件 GitHub Actions 编译

为 **极路由 GO（型号 HiWiFi HC5611，MT7628AN，16MB 闪存 / 128MB 内存）** 编译 **ImmortalWrt 24.10.7** 固件，预装：

- **easytier-mini**（官方 `EasyTier/easytier-mini` 预编译 `mipsel` 静态二进制，自带中文 LuCI 界面 `服务 -> EasyTier Mini`）
- **RustClash**（官方 `longwudf/rustclash` 预编译 `mipsel_24kc` `.ipk`，自带 LuCI 菜单 `服务 -> RustClash` 与 Web 面板）

使用官方 **ImmortalWrt ImageBuilder** 在 GitHub Actions 上构建，通常 **3～10 分钟**完成（无需完整源码编译三四个小时）。

---

## 1. 已核实的硬件与兼容性细节

| 项目 | 参数 / 结论 |
| --- | --- |
| 设备型号 | HiWiFi HC5611（极路由 GO / 极路由Go，不是 HC5661A 或 HC5962） |
| ImmortalWrt Profile | `hiwifi_hc5611`（`ramips/mt76x8`） |
| CPU / 浮点 ABI | MIPS 24KEc，MT7628 **无硬件 FPU**。已实测两个插件发行二进制均为 **MIPS32r2 + softfloat musl 静态链接**，完全兼容 |
| 闪存限制 | 16MB SPI NOR，`firmware` 分区上限 `IMAGE_SIZE = 15808 KiB`（15.44MB） |
| 固件体积 | 官方原版 sysupgrade 约 7.25MB，加入两个插件后预计约 **12～13.5MB**，预留约 2～3.5MB overlay 写配置 |
| 包管理器 | `opkg`（`.ipk`），两个插件均已注册进固件的 opkg 包数据库 |

### 为什么不直接装官方 `luci-app-easytier`？
官方 `luci-app-easytier` 面向完整版 `easytier-core`（解压后几十 MB，16MB 闪存放不下），且启动时会传 `--console-log-level`、`--check-config` 等参数；而 `easytier-mini` 源码里只识别 `-c/--config`、`-w/--config-server`、`--machine-id`、`--hostname`、`--secure-mode`，多传任意参数会直接报错退出。

因此本项目为 `easytier-mini` 单独编了一个轻量 `.ipk`（含 procd 启动脚本、UCI 配置和中文 LuCI 页面），启动时把 UCI 参数渲染成标准 TOML 放在 `/tmp`（不占闪存寿命），直接执行 `easytier-mini -c /tmp/easytier-mini/config.toml`。

---

## 2. 上传到 GitHub 并编译（网页操作即可，无需安装 git）

1. 在 GitHub 新建一个仓库（例如 `hc5611-immortalwrt`），建议选 **Public**（公开仓库 GitHub Actions 免费且不限时长）。
2. 把本目录里的**所有文件（含隐藏的 `.github` 和 `.gitattributes`）**上传到仓库根目录：
   - 网页上传：仓库首页点 `Add file` → `Upload files`，直接把整个文件夹拖进浏览器上传框（GitHub 会保留子目录结构）。
   - 或用 git 命令行（本目录已附 `.gitattributes`，强制所有脚本和工作流使用 LF 换行）：
     ```bash
     git init
     git add .
     git commit -m "Add HC5611 ImmortalWrt Actions build"
     git branch -M main
     git remote add origin https://github.com/<你的用户名>/hc5611-immortalwrt.git
     git push -u origin main
     ```
3. 进入仓库 `Settings` → `Actions` → `General`，在 **Workflow permissions** 处勾选 `Read and write permissions` 并保存（只在需要自动发布 Release 时必须，但建议提前打开）。
4. 进入仓库顶部 **Actions** 标签页，如提示启用工作流请点启用。
5. 选择左侧 **`ImmortalWrt 极路由GO (HC5611) 固件编译`** → 右侧 **`Run workflow`**：
   - `immortalwrt_version`：默认 `24.10.7`（也可填其他已发布的 24.10.x 版本）
   - `easytier_mini_version`：默认 `latest`（也可固定为 `v2.7.0`）
   - `rustclash_version`：默认 `latest`（也可固定为 `v1.0.6`）
   - `include_ppp`：默认 `false`（关闭 PPPoE 以省闪存；若你需要网线 PPPoE 拨号可勾上）
   - `extra_packages`：额外增删包，留空即可（例：`kmod-usb-storage` 或 `-luci-i18n-base-zh-cn`）
   - `publish_release`：勾选后编译完会额外在 **Releases** 页面发布固件
6. 点击运行，等待约 3～10 分钟：
   - 编译完成后进入该次 Action 详情页，底部 **Artifacts** 下载 `ImmortalWrt-HC5611-easytier-rustclash-<运行号>.zip`。
   - 解压后里面的 `*-hiwifi_hc5611-*-squashfs-sysupgrade.bin` 就是刷机固件，`sha256sums.txt` 可校验完整性，`build-info.txt` 有体积与空间统计。
   - 也可以直接打 tag 触发并发布 Release：`git tag v1.0.0 && git push origin v1.0.0`。

> 如果以后 24.10.7 官方目录下线或想换版本，可在 `Run workflow` 中修改版本号；若 ImageBuilder 报错找不到包或超尺寸，看 `build.log` 末尾提示调整 `extra_packages`。

---

## 3. 刷机说明（重要）

HC5611 在 ImmortalWrt 官方**只提供 `squashfs-sysupgrade.bin` 和 `initramfs-kernel.bin`，没有 `factory.bin`**。分区表（来自官方 DTS）为：
`0x00000 u-boot` / `0x40000 factory`(无线校准与 MAC) / `0x50000 firmware` (大小 `0xf70000` = 15808 KiB) / 末尾 `oem`、`bdinfo` 分区。**刷机不要动 `u-boot`、`factory`、`bdinfo` 分区**，否则会变砖或丢 MAC/无线校准。

### 情况 A：路由器当前已经在运行 OpenWrt / ImmortalWrt
1. LuCI 进入 `系统` → `备份与升级` → `刷写固件`，选择编译出的 `*-squashfs-sysupgrade.bin`。
2. 建议**取消勾选“保留配置并升级”**（旧配置与新插件混用容易出问题），确认镜像校验通过后刷写。
3. 或 SSH 执行（先把固件传到 `/tmp/firmware.bin`）：
   ```sh
   sha256sum /tmp/firmware.bin   # 对照 sha256sums.txt
   sysupgrade -n /tmp/firmware.bin
   ```

### 情况 B：路由器当前是原厂极路由（HiWiFi）固件
原厂 Web 界面通常不直接接受第三方固件，常见两条路：
- **已有 Breed 引导**：按住 Reset 上电进 Breed 恢复控制台（浏览器访问 Breed 地址，通常为 `192.168.1.1`），在 Breed 里选择刷入本 `sysupgrade.bin`，勾选“自动重启”。
- **原厂系统已获取 ROOT / SSH**：先备份原厂固件，再将 `sysupgrade.bin` 上传到 `/tmp`，确认 `cat /proc/mtd` 中名为 `firmware` 的分区存在后执行：
  ```sh
  cd /tmp
  # 核对 sha256 后再刷，mtd 分区名必须为 firmware
  mtd -r write firmware-sysupgrade.bin firmware
  ```
  （如果刷完卡在启动或想恢复，可用 TTL 串口 `115200` 或 Breed 重新刷入备份。）

---

## 4. 首次启动与上网设置

- **默认网口**：HC5611 只有一个 RJ45 网口，ImmortalWrt 默认把它设为 **LAN**（`br-lan` / `eth0`），IP **`192.168.1.1`**，root 初始**密码为空**（网页登录后立即去 `系统 -> 管理权` 改密码）。
- **WiFi**：ImmortalWrt 默认关闭无线射频。进 `网络 -> 无线` 找到 radio0 点 **启用**，并设置 SSID 与 WPA2 加密密码。
- **单网口如何上外网**（二选一）：
  - **无线中继**（适合出差酒店/随身场景）：在 `网络 -> 无线` 对上级 WiFi 点 `加入网络 (Join)`，会自动创建 `wwan` 接口并分配到 `wan` 防火墙区域（若提示无 wan 区域，可在接口里确认 `wwan` 协议 DHCP 并放入 `wan` 防火墙区）。
  - **网口改 WAN**：在 `网络 -> 接口` 添加新接口 `wan`，协议 `DHCP 客户端`，设备选 `eth0`（此时电脑改用 WiFi 连路由器进后台），防火墙区域选 `wan`。

---

## 5. 插件使用说明

### EasyTier Mini（LuCI：服务 -> EasyTier Mini）
- 固件里默认 **未启用**（`enabled=0`），填好参数再勾选启用：
  - `网络名称` / `网络密码`：与对方 EasyTier 节点一致（完整版 EasyTier 请同样设置，mini 默认 AES-GCM 加密可互通）。
  - `本机虚拟 IPv4`：固定填如 `10.144.1.2`；或留空让自动分配 / 勾 DHCP。
  - `对端节点 (Peers)`：默认公共节点 `tcp://public.easytier.cn:11010`，也可换成你自己的公网服务器 `tcp://你的IP:11010`。
  - `监听地址`：默认不监听（纯出站连接，NAT 穿透场景够用）；需要直连可填 `udp://0.0.0.0:11010`。
  - `Web 配置服务器 URL`：可选，填入后额外以 `--config-server` 方式接入 EasyTier Web 控制台。
- 相关命令：
  ```sh
  /etc/init.d/easytier-mini enable|disable|start|stop|restart
  logread -e easytier-mini
  ip addr   # 查看 tun 网卡与虚拟 IP
  ```
- mini 限制：不支持 KCP/QUIC 隧道、Magic DNS、Socks5 代理、端口转发等完整版附加功能（配置里的不支持项会被忽略）。

### RustClash（LuCI：服务 -> RustClash）
- 固件安装后默认随系统启用，服务面板走独立 Web 管理界面：`http://192.168.1.1:9090/`（LuCI 菜单“服务 -> RustClash”可查看状态与进入面板）。
- 首次使用查看独立面板密码（用户名 `admin`）：
  ```sh
  cat /etc/rustclash/admin.token
  ```
  进入面板后导入订阅链接，选择节点/策略组即可开启分流。独立面板只建议在可信局域网内使用（HTTP 无加密）。
- 低内存模式 `rustclash.config.low_memory` 默认 `auto`（≤256MB 内存自动开启低内存模式）。订阅和规则数据保存在闪存 `/etc/rustclash`（overlay 约 2～3MB），**建议控制订阅数量和远程规则集规模**，避免写满闪存导致无法保存系统配置。可用 `df -h /overlay` 检查剩余空间。
- 如果暂时不用它省电省内存：`/etc/init.d/rustclash stop && /etc/init.d/rustclash disable`。

### 两个插件一起跑的现实预期
MT7628 是 2014 年代的单核 575MHz MIPS，128MB 内存跑系统 + LuCI 后还剩约 60～80MB，同时跑 EasyTier + RustClash 内存够用，但 CPU 加解密吞吐有限（百兆内轻量分流/回家组网没问题，跑满百兆高强度代理不现实）。

---

## 6. 本机 Ubuntu 手动测试构建（不用 GitHub 也可以）

脚本本身不依赖 GitHub 环境（仅在 GitHub 里运行时会自动使用 `GITHUB_TOKEN` 避免 GitHub API 限流）：

```bash
sudo apt-get update
sudo apt-get install -y build-essential libncurses-dev gawk gettext libssl-dev \
  xsltproc rsync unzip zip python3 curl zstd file

# 在工程根目录执行：
bash scripts/build-firmware.sh
# 产物在当前目录的 output/ 下
```

也可以指定版本：`IW_VERSION=24.10.7 ET_MINI_VERSION=v2.7.0 RUSTCLASH_VERSION=v1.0.6 bash scripts/build-firmware.sh`。
