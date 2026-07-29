# Turnscan

STUN/TURN 扫描与分块任务工具。自动产出的结果聚合在各任务目录 `runs/<任务>/` 下，顶层 `results/` 用于手工归档精选成果。请仅扫描已获得明确授权的资产。

## 环境要求

- Linux x86_64（ARM 机器需要重新编译）
- Python 3
- `flock`（通常由 `util-linux` 提供）
- Go（仅重新编译时需要）

## 目录说明

```text
turnscan/
├── turn_scan          # 扫描器
├── turn_scan.go       # 扫描器源码
├── run_scan.sh        # 分块任务执行器
├── watchdog.sh        # 任务队列守护脚本
├── queue.txt          # 热加载任务队列
├── generate_chunk.py  # 按需生成分块
├── credentials.txt    # 账号密码字典
├── results/           # 手工归档的精选结果（脚本不会自动生成）
├── runs/              # 任务工作目录
└── logs/              # 日志
```

仓库只包含代码与文档。`turn_scan` 二进制需要自行编译；`queue.txt`、`logs/`、`runs/` 在首次运行时自动生成；顶层 `results/` 需要自行创建，用于手工归档成果 —— 自动产出是每个任务目录下的两份聚合文件 `runs/<任务>/results_all.txt`（中继验证通过）和 `protocol_results_all.txt`（协议识别）；`credentials.txt` 为公开的弱口令字典（可自由增删），缺失时会使用扫描器内置的默认字典。

## 直接扫描

目标文件每行填写一个 `IP:端口`：

```text
192.0.2.10:3478
192.0.2.10:3479
192.0.2.10:5349
```

运行：

```bash
cd turnscan
./turn_scan -p 500 -c 100 \
  -cred-file credentials.txt \
  -out turn_results.txt \
  -proto-out protocol_results.txt \
  targets.txt
```

默认会把 `credentials.txt` 追加在内置字典之后；如需只用文件中的凭据，加 `-cred-replace`（分块任务里对应环境变量 `CRED_REPLACE=1`）。

`turn_results.txt` 只保存通过中继验证的结果，`protocol_results.txt` 还会包含仅识别到 STUN/TURN 协议的目标。

## 分块任务

在 `runs/` 下建立任务目录：

```text
runs/AS1234-JP-Provider/
├── cidrs_input.txt
└── plan.txt
```

`cidrs_input.txt` 每行填写一个 CIDR。`plan.txt` 示例：

```ini
name=AS1234-JP-Provider
ports=3478,3479,5349
targets_total=196608
chunk_lines=300000
estimated_chunks=1
```

把任务目录名称加入 `queue.txt`：

```text
AS1234-JP-Provider
```

watchdog 每 60 秒重新读取队列，运行期间可以继续追加任务，不需要重启服务。然后启动：

```bash
systemctl start turnscan-watchdog
```

也可以直接运行单个任务：

```bash
P=12000 C=1500 CHUNK_LINES=300000 \
  ./run_scan.sh runs/AS1234-JP-Provider
```

每次只生成一个分块，扫描完成后自动删除。`.done` 和 `complete` 文件用于断点恢复。

## 状态检查

```bash
systemctl status turnscan-watchdog
tail -f logs/watchdog.log
pgrep -af 'turn_scan|run_scan|watchdog'
```

当前推荐参数：

```text
P=12000
C=1500
CHUNK_LINES=300000
```

## 部署到其他 VPS

```bash
git clone https://github.com/lyaurora/test.git /tmp/test-repo
cp -r /tmp/test-repo/turnscan ./turnscan && cd turnscan
go build -o turn_scan turn_scan.go          # 编译扫描器（x86_64 / ARM 通用）
chmod 700 turn_scan run_scan.sh watchdog.sh generate_chunk.py
```

随仓库分发的 `credentials.txt` 是一份公开的弱口令字典，每行一条 `user:pass`，可自行扩充；不需要时删除文件即可，扫描器会退回内置默认字典。

如需哨兵式常驻调度，可把旧的 systemd 单元复制过来或新建 `/etc/systemd/system/turnscan-watchdog.service`，然后：

```bash
systemctl daemon-reload
systemctl enable --now turnscan-watchdog
```
