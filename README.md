# colab-comfyui

基于 **Google Colab CLI + OpenSSH 端口转发**，在 Google Colab GPU（L4 / A100 / T4）上一键部署、运行并管理 **ComfyUI**（FLUX 生图 / Wan 2.2 生视频）的轻量脚本工具集。

## 核心特点

* **零公网暴露**：复用本地 `~/.ssh/config` 中的 `colab ssh --proxy-mode` 隧道，将云端 `8188` 转发到本机 `http://127.0.0.1:8188`，无需 ngrok / cloudflare。
* **不囤大模型、不爆 Google Drive**：利用 Colab 机房高速下行（`aria2c` 16 线程）从 HuggingFace 现用现下官方 Comfy-Org FP8 模型，关机随容器销毁。
* **一键回传 & 关机止损**：支持 `rsync` 拉取成品回 WSL 或 Windows 目录，并可一键“先同步成品再停机”，避免忘关 GPU 白烧 Compute Units。

---

## 前置要求（WSL 环境）

1. 已安装并登录 `colab` CLI（`colab usage` 可正常返回）。
2. 已在 `~/.ssh/config` 中配置 `colab-dev`（示例）：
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
3. 已安装 `rsync`、`ssh`、`tar`。
4. （可选）复制配置文件自定义默认参数：
   ```bash
   cp .env.example .env
   ```

---

## 4 步日常闭环

### 第 1 步：启动 Colab GPU 运行时
```bash
# 默认启动 L4 (24GB VRAM，生图与轻中量视频性价比最高)
./scripts/colab-up.sh

# 需要跑高画质大图/大视频时可切 A100
./scripts/colab-up.sh --gpu A100 --high-mem
```

### 第 2 步：一键安装 ComfyUI 并拉取 FP8 模型
```bash
# 查看内置模型预设
./scripts/colab-models.sh --list

# 安装 ComfyUI + Manager + FLUX.1 Dev FP8（推荐首次跑通）
./scripts/colab-setup.sh --models flux-dev

# 或者同时拉取 FLUX 生图 + Wan 2.2 5B 图生视频
./scripts/colab-setup.sh --models flux-dev,wan22-5b
```

### 第 3 步：开端口转发并在 Windows 浏览器打开
```bash
./scripts/colab-tunnel.sh
```
终端提示就绪后，在 Windows 浏览器访问：**http://127.0.0.1:8188**
* 新手上手：直接点左上角 `Workflow -> Browse Templates`，选择 FLUX 或 Wan 2.2 模板，改 Prompt 点 `Run` 即可。
* 按 `Ctrl+C` 只关闭本地隧道，不会关停云端 GPU。

### 第 4 步：拉回成品并关机止损
```bash
# 同步成品到仓库 outputs/ 目录并立即停止 Colab 会话
./scripts/colab-down.sh --sync

# 若想直接归档到 .env 中配置的 Windows 目录（如 D 盘）
./scripts/colab-down.sh --sync --to-win
```

---

## 其他常用命令

```bash
# 查看活跃会话、Compute Units 余额、远端 GPU 显存与 ComfyUI 状态
./scripts/colab-status.sh

# 运行中途追加模型预设，或下载任意自定义 LoRA/模型 URL
./scripts/colab-models.sh wan22-i2v-14b
./scripts/colab-models.sh --url <MODEL_URL> --dir loras

# 单独拉取成品（可选 --workflows 顺便拉取云端工作流 JSON）
./scripts/colab-sync.sh --to-win --workflows
```

---

## 常见问题

* **重连报错 HTTP 429**：可能是上次异常断开残留了僵尸 SSH 会话，执行一次 `colab ssh -s dev --force` 清理旧会话后再重连。
* **WSL2 端口在 Windows 浏览器打不开**：尝试加 `--bind-all` 参数：`./scripts/colab-tunnel.sh --bind-all`。
* **自定义模型预设**：直接编辑 `config/models.conf`，下次执行 `colab-models.sh` 自动生效。
