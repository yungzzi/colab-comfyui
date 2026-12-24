# colab-comfyui

基于 **Google Colab CLI + OpenSSH 连接复用 + FastAPI 极简控制台**，在 Google Colab GPU（L4 / T4 / A100）上一键部署、运行并管理 **ComfyUI**（FLUX 生图 / Wan 2.2 生视频）的轻量工具集。

## 核心特点

* **极简本地 Web 控制台（`./comfy ui`）**：基于 `uv` + `FastAPI`，浏览器打开 `http://127.0.0.1:8787` 即可点选 GPU、勾选模型、看实时日志与 Compute Units 余额、一键进入 ComfyUI、红色按钮一键关机。
* **成品与工作流直写 Google Drive（0 秒关机等待）**：ComfyUI 与几十 GB 大模型放在 Colab 临时高速盘 `/content`（不占网盘空间）；通过 `--output-directory` 把生成的成品 PNG/视频直写到 `MyDrive/colab-comfyui/outputs/YYYY-MM-DD/`，关机即走零等待。
* **SSH 连接复用（彻底解决 HTTP 429）**：内置 OpenSSH `ControlMaster`，端口转发隧道、状态监控、追加模型和 Agent 终端操作共享同一条 SSH 通道。
* **终端 / Agent 友好**：同一套底层脚本同时提供统一总控命令 `./comfy`，人类点网页与 AI Agent 敲终端无缝协同。

---

## 前置要求（WSL 环境）

1. 已安装并登录 `colab` CLI（`colab usage` 可正常返回）。
2. 已安装 `uv`、`ssh`、`tar`（可选 `rsync`）。
3. 已在 `~/.ssh/config` 中配置 `colab-dev`：
   ```sshconfig
   Host colab-dev
       HostName colab-dev
       User root
       IdentityFile ~/.ssh/id_ed25519_colab
       IdentitiesOnly yes
       ProxyCommand colab ssh --proxy-mode -s dev -i ~/.ssh/id_ed25519_colab
       StrictHostKeyChecking no
       UserKnownHostsFile /dev/null
   ```
4. （可选）自定义默认配置：`cp .env.example .env`。

---

## 推荐用法 1：极简 Web 控制台（最省心）

```bash
./comfy ui
```
在 Windows 浏览器打开：**http://127.0.0.1:8787**
1. 选择 GPU（如 `L4` 或 `T4 + 高内存`），勾选模型预设（如 `flux-schnell`），保持勾选 **成品直写 Google Drive**。
2. 点击 **「一键启动全流程」**，右侧实时查看开机、挂载 Drive、安装和下载进度。
3. 顶部绿色按钮 **「打开 ComfyUI (:8188)」** 点亮后直接点击作图，所有图片自动存入 Google Drive。
4. 玩完直接点右上角红色 **「停止并释放 GPU」** 即可止损算力。

---

## 推荐用法 2：单入口 CLI（终端 / AI Agent 专用）

```bash
# 一条命令完成：开机 -> 挂 Drive -> 装 ComfyUI -> 拉模型 -> 开 8188 隧道
./comfy start --gpu T4 --high-mem --models flux-schnell --verbose

# 查看余额、GPU、Drive 与 ComfyUI 状态
./comfy status

# 查看模型预设，或在运行中追加模型 / 自定义 LoRA URL
./comfy models --list
./comfy models wan22-5b
./comfy models --url <MODEL_URL> --dir loras

# 停止并释放 Colab GPU（停止计费）
./comfy stop
```

---

## 目录结构

```text
colab-comfyui/
├── comfy                   # 统一总控 CLI 入口 (start / stop / status / models / tunnel / ui)
├── pyproject.toml          # uv + FastAPI 依赖定义
├── config/models.conf      # 官方 Comfy-Org 模型预设清单
├── web/                    # FastAPI 后端与单页极简控制台 (index.html)
├── scripts/                # 模块化本地控制脚本 (含 SSH ControlMaster 复用)
├── remote/                 # 自动同步到 Colab 容器执行的脚本
└── workflows/              # 可纳入 Git 管理的 ComfyUI 工作流 JSON
```

---

## 进阶：配置 SSH 私有高速中转（彻底摆脱 Colab WebSocket 限速）

`colab ssh` 默认通过 Google WebSocket 网关转发，带宽约几十 KB/s；若你拥有一台海外 VPS（如香港节点），可复用其已有的 `22` 端口做**零公网暴露的纯内网反向中转**，加载 ComfyUI 只需 1~2 秒：

1. 在本地生成一把**专用中转密钥**（绝不上传主私钥）：
   ```bash
   ssh-keygen -t ed25519 -N "" -C "colab-comfyui-relay" -f ~/.ssh/id_ed25519_colab_relay
   ```
2. 将公钥加权限锁后追加到中转 VPS 的 `~/.ssh/authorized_keys`（禁止 Shell 登录、禁止执行命令、仅允许绑定 `127.0.0.1:18188`）：
   ```text
   restrict,port-forwarding,permitlisten="127.0.0.1:18188",command="/bin/false" ssh-ed25519 AAAA... colab-comfyui-relay
   ```
3. 在本地 `.env`（已被 `.gitignore` 忽略）填写：
   ```bash
   RELAY_SSH_HOST="azure"
   RELAY_REMOTE_HOST="YOUR_VPS_IP"
   RELAY_REMOTE_USER="YOUR_USER"
   RELAY_REMOTE_PORT="22"
   RELAY_BIND_PORT="18188"
   RELAY_KEY_PATH="~/.ssh/id_ed25519_colab_relay"
   ```
4. 重启 `./comfy ui` 或执行 `./comfy start`，即自动启用高速私有中转通道。

---

## 常见问题

* **L4 申请遇到 503 缺货**：控制台默认开启详细日志，可直接看到 503 重试；如暂时缺货可切换 `T4 + 高内存` 或 `A100`。
* **自定义模型预设**：直接编辑 `config/models.conf`，刷新控制台页面即可生效。
* **Google Drive 清理建议**：成品单张约 1~2MB，定期从 Drive 下载并归档到本地即可，几十 GB 基础大模型始终只留在 Colab 临时盘，不会占满 Drive 免费配额。
