# Tasks

## 1. dav1d cross-build

- [x] 1.1 `third_party/build/dav1d.sh` 骨架与工具闸门：缺 meson/ninja 时打印两条免 root 安装命令并以非零退出；验证：在一台没有 meson 的 shell 里跑它，输出含 `meson` 与 `ninja` 的安装行且 `$?` 非 0。**落地 2026-12-05**：`DAV1D_HOST_TOOLS=/nonexistent PATH=/usr/bin:/bin bash dav1d.sh --gate-only` → 两条 curl 安装行 + exit=1；本机已按该法装好 meson 1.6.1 / ninja 1.12.1 到 `~/cybuild/host-tools/bin`
- [x] 1.2 下载并校验 dav1d 1.5.4 源码（sha256 固定进脚本），写 meson cross-file（clang 15、`--target=<abi>-linux-ohos`、sysroot、`-fPIC`；x86_64 加 `-Denable_asm=false`，无 nasm）；验证：`libdav1d.a` 的 `readelf -h` 对 arm64-v8a 报 AArch64、对 x86_64 报 x86-64，`nm` 里有 `dav1d_open`，`$OUT/lib/pkgconfig/dav1d.pc` 存在且 `pkgconf --libs dav1d` 回答 `-ldav1d`。**落地 2026-12-05**：sha256 `686616b7…a5c5` 固定；两 abi 归档 1.12 MB / 0.85 MB，AArch64 与 X86-64 各四入口 present；`pkgconf --libs` 回 `-L…/lib -ldav1d -pthread -ldl`；16-bit 路径在归档里（871 个 `_16bpc` 符号），arm64 汇编走 NEON、x86_64 因无 nasm 关 asm
- [x] 1.3 把 dav1d 接进 `paths.sh` / `build-all.sh`，顺序在 FFmpeg 之前；验证：`build-all.sh arm64-v8a` 的日志里 dav1d 的 "install" 段出现在 ffmpeg 的 `=== configure ===` 之前

## 2. FFmpeg 与链接

- [x] 2.1 `ffmpeg.sh` 加 `--enable-libdav1d`，并在 configure 之后断言 `config.h` 里 `CONFIG_LIBDAV1D 1`（不是 1 就退出，不许静默退回 hwaccel 包装器）；验证：重编后 `config.h` 该行为 1，"External libraries" 列表里出现 libdav1d，`nm libavcodec.a` 里有 `ff_libdav1d_decoder` 而不再只有 `ff_av1_decoder`
- [x] 2.2 CMake `DEP_LIBS` 加 `libdav1d.a`（plain，不进 whole-archive），重链；验证：`readelf --dyn-syms` 仍只有 `_init/_fini` 两个导出（dav1d 符号被 `--exclude-libs` 吃掉），NEEDED 不变，`.so` 体积增量与 HAR 体积增量记录在文档里

## 3. 播放与阶梯

- [x] 3.1 夹具：`tests/ladder/gen.py` 增加一条 10-bit（`yuv420p10le`）1080p AV1 素材，与现有 8-bit 两条一并生成；验证：三条 AV1 夹具的 `ffprobe` 显示 `av01`，10-bit 那条 `pix_fmt=yuv420p10le`
- [x] 3.2 `CodecLadder` 的 AV1 两项从"只记录"改为断言（1080p 8-bit ≥ 90/96、10-bit > 0 且记录、4K > 0 且记录），跑模拟器；验证：`CodecLadder` 全绿，日志里三条 AV1 的 drawn/dropped/耗时被抄进 `docs/integration.md` 的表格
- [x] 3.3 `FfMain` 路径跑一次 `-decoders`，确认 `av1` 一行的解码器名包含 `libdav1d`；验证：该套件/命令输出粘进文档，作为"不是只有 hwaccel 包装器"的第二个独立证据

## 4. 交付面

- [x] 4.1 许可证：`LICENSES/dav1d-BSD-2.txt` + `THIRD_PARTY_LICENSES.md` 增加 dav1d 1.5.4 行（BSD-2-Clause，读上游 LICENSE 原文，标注静态链入）；验证：`openspec validate dav1d-av1 --strict` 过，HAR 的 `LICENSES/` 里能看到该文件
- [x] 4.2 文档：`docs/integration.md` 的 1.5 节 AV1 结论改为指向本变更，并新增 dav1d 节（版本、构建方式、阶梯数字、VM 性质、真机待办）；验证：按文档里的命令重跑一遍阶梯，数字与表一致
- [x] 4.3 回归：模拟器上跑 `CodecLadder`、`FfMain`、`GoldenDecode`、`SubtitleGolden`、`MultiInstance`、`Concurrency`；验证：全部通过（已知 flaky 单独标注），结果写进文档

## Workflow follow-up

- 真机 DEL-AL20 上线后补 4K AV1 与 10-bit 的真机数字，并据此收紧阶梯阈值。
- 归档本变更前确认 sdk-consumer 的 1.5 记录已互相引用。
