# 协议测试台（谁测谁本地起，容器复用）

2026-12-23 起的约定：**不再依赖任何固定远端测试机**（原 Mac 台 192.168.50.20 已退役）。
跑 `ProtocolRegression` 前，测试者在本机用 docker 起三个服务：

| 容器 | 镜像 | 宿主端口 | 账号 | 片源 |
| --- | --- | --- | --- | --- |
| cyplayer-bed-ftp | fauria/vsftpd | 2121（被动 42000–42100） | cyp / cyp-pass | 根下只有 golden.mp4（+ 可选真实 4K60 片源） |
| cyplayer-bed-sftp | atmoz/sftp:alpine | 2222 | cyp / cyp-pass | /golden.mp4（+ 可选真实 4K60 片源） |
| cyplayer-bed-smb | dperson/samba | **4445** | cyp / cyp-pass | 共享 `share`（只有 golden.mp4，+ 可选真实 4K60 片源） |

- **容器复用，不频繁删除**：`up` 只启动已有容器、缺什么建什么；`down` 只停不删。
  仅当容器自身布局变了（media 目录 / PASV 地址，记录在容器 label 上）或显式 `-Recreate` 才重建。
- **served 目录要干净**：ftp/smb 挂 `tests/beds/media`（脚本从 rawfile 拷入协议用例用到的
  golden.mp4，gitignore）。别把整个 rawfile 挂上去——夹具会淹没在 ~40 个无关文件里不好找。
- SMB 用 4445 不用 445：Windows 自身 SMB 服务占着 445；`smbp://` 支持 `host:port`。
- SFTP 主机密钥固定为 `keys/sftp_host_ed25519`（一次性测试密钥，非秘密）——
  `sftp_verify_host_passes_when_the_key_is_known` 的 known_hosts 写死了这把公钥。
- 模拟器经 `10.0.2.2` 访问宿主；真机走局域网时 `-PasvAddress <宿主 WLAN IP>`
  （PASV 应答地址必须是客户端可达的地址；地址变了脚本只重建 FTP 一个容器）。

## 用法

```powershell
pwsh tests/beds/start-bed.ps1 up                              # 模拟器（已有容器直接启动）
pwsh tests/beds/start-bed.ps1 up -PasvAddress 192.168.50.220  # 真机（宿主 WLAN IP）
pwsh tests/beds/start-bed.ps1 down                            # 只停不删，留着复用
pwsh tests/beds/start-bed.ps1 up -Recreate                    # 显式全量重建（少用）
```

## 真实 4K60 片源（可选，gitignore）

`ftp_plays_the_real_4k60_source` 用例要真实编码器输出的 4K60 HEVC（合成阶梯夹具之外的
真实世界冒烟）。获取：

```powershell
pwsh tests/beds/get-media.ps1        # 下载 ~328 MB 全片到 scratch + 流拷贝裁前 10 s
pwsh tests/beds/start-bed.ps1 up     # 装载（ftp/smb 走挂载，sftp docker cp）
```

- 来源：PlayReady 测试内容的 Big Buck Bunny 明流（HEVC Main10 3840×2160 60fps ~24 Mbps）。
  **Big Buck Bunny © 2008 Blender Foundation / www.bigbuckbunny.org，CC-BY 3.0**。
- 产物 `media/bbb-4k60-hevc.mp4`（~49 MB / ~10 s，流拷贝不重编码）；缺席时用例记
  device-pending 不红。media 目录只放用例用到的文件，别挂整个 rawfile。

脚本内注释记录了三个实测坑（vsftpd 反向 DNS 12 s、fauria 的 local_root、
atmoz 的 chroot 属主检查），详见 `docs/integration.md` 的协议测试台节。