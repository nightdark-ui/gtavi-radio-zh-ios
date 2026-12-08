# gtavi-radio-zh-android → iOS 移植可行性分析

分析对象：https://github.com/cuicui-V5/gtavi-radio-zh-android （master，v1.1.1，2026-12-07 最后提交）
分析时间：2026-12-08

---

## 0. 结论（TL;DR）

**能移植，而且核心资产（识别引擎 + 字幕/指纹数据）几乎零改动。**
真正的成本不在算法，而在三件事：**录音壳层重写**（约 1,050 行 Android 专用代码作废）、**UI 重写**（约 750 行 Compose → SwiftUI）、**分发**（App Store 基本走不通，只能自签 / TestFlight / ad-hoc）。

| 维度 | 判定 |
|---|---|
| C++20 识别内核（11 文件 / ~250 KB 源码） | ✅ 直接编进 iOS，预计只需改 1 个日志宏 + 换掉 JNI 入口 |
| 指纹/字幕数据（195 MB 基础包、1.87 GiB 警用包） | ✅ 格式自洽（`GSFPIDX1`/`SQLite`/`WVT1`/`SPF1`），与平台无关 |
| 多麦阵列（4/3 声道 + GCC-PHAT 波束） | ❌ iOS 拿不到内置麦多通道，这层能力直接丢失（有替代方案，见 §4.1） |
| Android 采集自适应（8 级探测/黑名单/哨兵） | ❌ 基本全是 Android HAL/ODM 垫片，iOS 不需要也不存在 |
| 数据层（SQLite、mmap、包解压、zip 导入） | 🔁 小改，且 iOS 上反而更简单（bundle 内直接 mmap，省掉 195 MB 复制） |
| UI / 设置 / 调试面板 | 🔁 1:1 重写，逻辑可照抄 |
| 上架 App Store | ❌ 三重阻碍：IP（Rockstar 素材）、GPLv3、后台音频审查 |
| 自用 / 小范围分发 | ✅ TestFlight（90 天）/ 付费账号 ad-hoc（100 台）/ 免费账号 7 天重签 |

**工作量：熟练 iOS + C++ 的一个人 3–5 周出可用版本（MVP 约 12–15 人日），完整对齐 Android 体验 6–8 周。**

---

## 1. 项目结构拆解

```
Android 壳（Kotlin ~3,700 行，Jetpack Compose）
├─ AudioCaptureManager.kt  1,050 行  8 级采集探测 / 黑名单 / 崩溃哨兵 / 设备枚举   ← 硬耦合 Android
├─ RecognitionController.kt  570 行  线程编排 + 24 元素 telemetry 解包 + 字幕插值   ← 逻辑可照抄
├─ SubtitleScreen.kt         330 行  居中歌词式滚动 / 3.5s 自动隐藏 / 防烧屏渐隐   ← 重画
├─ SettingsSheet.kt          420 行  语言/灵敏度/麦克风策略/7 滑杆/配色/包开关
├─ DebugDiagnostics.kt       300 行  250 行环形日志 + 一键复制
├─ SubtitleRepository.kt     290 行  只读 SQLite（两套 schema）+ 时长缓存
├─ ResourcePackManager.kt    190 行  assets 解包 → filesDir/packs/<id>/
├─ PolicePackImporter.kt     140 行  SAF + ZipInputStream 流式解压 + 剩余空间检查
├─ SettingsRepository.kt     170 行  DataStore Preferences
└─ NativeEngine.kt            50 行  JNI 声明（14 个函数）

C++20 内核（app/src/main/cpp，~250 KB）
├─ audfprint_extractor  哈希提取（20-bit audfprint + combined 白化 + 4 子带）
├─ fp_index             GSFPIDX1 mmap 倒排索引 + 投票/稀有度/TF-IDF/Top-K
├─ mic_array_dsp        80 Hz HPF / 镜像检测 / GCC-PHAT 波束 / 相干去混响 / 重采样到 11.025k
├─ spectral_denoiser    MCRA 在线维纳谱减
├─ conversation_engine  GSCNV1（118 话题 / 35,485 句）上下文收敛
├─ police_matcher       WVT1(DCT) + SPF1(Bark) 两阶段精排 + 包络 NCC
├─ tracker              状态机（SEARCHING/SWITCHING/LOCKED/LOST）+ 滑行/尾音去重
├─ recognition_session  4 级 Tier 级联 + 双域(前景/背景) + 线程池/降频
└─ engine_jni.cpp       ← 唯一依赖 <jni.h> 的文件

数据（不进 Git，Release 单独发）
├─ base_packs.zip   141.1 MiB  radio(5,056 轨) / music(798) / npc(35,485 + conversations.bin)
└─ police_pack.zip   1.87 GiB  112.8 万变体 → 去重 schema，114.5 万字幕
APK 208 MB（内置基础库）
```

上游来源：`liusihang/Veyra-LocalizationPlus`（Veyra-NRVideo 的 fork，**GPL-3.0**）。本仓库自身**没有 LICENSE 文件**（GitHub 显示 license = null），README 只声明"遵循上游协议" → 实际应按 GPLv3 派生作品对待。

---

## 2. 为什么说内核几乎可以原样移植（证据）

1. **平台分支已经写好**：`fp_index.cpp` / `conversation_engine.cpp` 里只有 `#ifdef _WIN32`（CreateFileMapping）与 `#else`（`::open` + `::fstat` + `::mmap(PROT_READ, MAP_PRIVATE)` + `::madvise(MADV_RANDOM)`）两条路。`#else` 分支就是**纯 POSIX**，arm64 Darwin 上一字不改即可编译（`MADV_RANDOM`、`fstat`、64 位 `off_t` 都存在于 libSystem）。
2. **JNI 完全隔离**：只有 `engine_jni.cpp` include `<jni.h>`；`recognition_session.*` 等核心文件只吃 `const int16_t*/const float* + size_t`，输出一个 POD `StepSnapshot`。所以"换壳"成本 = **写一个 C/Obj-C++ façade（约 200 行）**，不是逐类改编。
3. **已经有宿主机构建路径**：`CMakeLists.txt` 里有 `GAMESUB_BUILD_HOST_TEST`，非 Android 时走 `find_package(ZLIB)`（找不到就 `GAMESUB_NO_ZLIB`，降级不支持 police 精排）、产出 `test_engine`（`host_test.cpp` 自带 `bench_suite`/`extract`/`index`）。这说明作者本来就在 PC 上跑同一套核心做校验。
4. **没有 SIMD / 没有 Android 私有 API**：不开 NEON/SSE intrinsic，FFT 是手写 radix-2（`mic_array_dsp.hpp` 里的 `fft_complex` + cos/sin 表）；CLANG/libc++ 上无障碍。
5. **音频前端本来就接受任意输入**：`MicArrayDsp(input_rate, channels)` 支持 1–4 声道、8–192 kHz，内部自己重采样到 11,025 Hz。所以 iOS 只需把 `AVAudioEngine` tap 的 buffer 以 interleaved float 塞进 `push_interleaved_float()`，无需关心硬件采样率。
6. **线程/内存模型是实时安全的**：`SpscRingBuffer` 无锁无分配（`alignas(64)` 原子 + memcpy），采集线程路径不 malloc；工作线程的分配都在 `configure()` 与匹配器 workspace 里预分配。iOS 上同样适用。
7. **格式断言对 arm64 成立**：`static_assert(sizeof(IndexHeader)==64)`、`#pragma pack(1)` 的 `CnvHeader(128)`/`CnvClip(28)`/`DctTemplateReader::Entry(12)` 在 clang arm64 上成立；arm64 是小端，和磁盘格式（隐式 LE `memcpy` + `read_u32_le`）一致。

**需要改的**：`engine_jni.cpp` → 新写 `gamesub_c_api.h/.mm`；`recognition_session.cpp` 里 3 行 `LOGI` 宏（本来就是 `#ifdef __ANDROID__` 守护，非 Android 编译成空操作，可顺手换成 `os_log`）；`CMakeLists.txt` 加 iOS 分支。

---

## 3. 层级别映射表

| Android | iOS 对应 | 难度 |
|---|---|---|
| `AudioRecord` + `CHANNEL_IN_*` / `setChannelIndexMask` / `setPreferredDevice` | `AVAudioEngine.inputNode.installTap` + `AVAudioSession.setCategory(.record/.playAndRecord)` | 🔁 重写 |
| 8 级探测 / 伪立体声 / 死声道 / 黑名单 / 崩溃哨兵 / AppOps 抢占 | **无对应，也不需要**（iOS 只有一条系统路由，多麦波束由系统自己做） | ❌ 删 |
| `AudioDeviceCallback` USB/耳麦热插拔 | `AVAudioSession.routeChangeNotification` | 🔁 小 |
| `FLAG_KEEP_SCREEN_ON` | `UIApplication.shared.isIdleTimerDisabled = true` | ✅ 一行 |
| 沉浸式 + `sensorLandscape` | `prefersStatusBarHidden` / `prefersHomeIndicatorAutoHidden` / Info.plist 仅横屏 | ✅ |
| RECORD_AUDIO 运行时权限 | `NSMicrophoneUsageDescription` + `AVAudioApplication.requestRecordPermission`(iOS 17+)/`AVAudioSession` | ✅ |
| `SQLiteDatabase.openDatabase(READONLY)` | `sqlite3_open_v2(..., SQLITE_OPEN_READONLY)`（libsqlite3.tbd）或 GRDB/FMDB | 🔁 小 |
| assets 解包 → `filesDir/packs/` | **可省**：基础包直接放 bundle，`mmap` + 只读打开；`durations.cache.bin` 改写 `Caches/` | ✅ 更简单 |
| SAF `OpenDocument` + `ZipInputStream` 流式解压 + `StatFs` | `UIDocumentPickerViewController` + 安全作用域 URL + ZIPFoundation 流式解压 + `volumeAvailableCapacityForImportantUsage` | 🔁 小 |
| `DataStore Preferences` | `UserDefaults` / `@AppStorage` / 一个 Codable JSON | ✅ 一行级 |
| Compose `LazyColumn` 居中歌词 + 3.5 s 自动隐藏 + 防烧屏渐隐 | SwiftUI `ScrollViewReader`/`List` + 手势 + `withAnimation` | 🔁 重画 |
| `SystemClock.elapsedRealtime()` | `CACurrentMediaTime()` / `mach_absolute_time()` | ✅ |
| 线程优先级 `Process.setThreadPriority` | 无直接对应，用 `DispatchQueue(qos:)` + AudioUnit 线程即可 | ✅ |

---

## 4. 三个真正的硬约束

### 4.1 多麦阵列能力丢失（最大的实际损失）

- Android 端能拿 4ch / 3ch（`channelIndexMask` 0xF/0x7）、`FRONT|BACK` 双物理麦、三星 `@:both`，再上 GCC-PHAT 时延对齐波束 + 交叉谱相干去混响。
- iOS 侧：内置麦默认**单声道**；iOS 14+ 可以在支持 `.stereo` 极化的设备上用 **data source + `setPreferredPolarPattern(.stereo)`** 拿到 **2 声道**；**4 声道内置麦不可能**（波束成形在系统内部，不暴露给 App）。只有外接 USB-C 声卡才能 >2 声道。
- 而且 `AVAudioSessionMode.measurement`（最能关掉系统处理的模式）**会强制只用主麦 = 单声道**。所以"2 声道"和"最干净信号"二选一。
- 结论：iOS 版实际运行在 **单麦 48 kHz** 档位，相当于 Android 的兜底 Tier，`view = Ch0`，`Beam/Coh` 视图永远不会生成（`MicArrayDsp` 在 `channels==1` 时自动只产 Ch0）。
- 补偿手段：iPhone 的 ADC/麦克风信噪比普遍优于中端安卓；A 系列单核性能更高，可以把 2.35 s 窗 + 4 相位 + 4 子带全部打开而不降频；算法侧还有 Tier 1–4 级联 + 4.5 s 长窗 + NPC 上下文收敛 + police 的 WVT1/SPF1 精排，README 自己也说"最保守百元机单麦亦可用"。
- **必须实测**：外放音量小 + 距离 2–3 m 时，单麦召回到什么水平。建议先做 §6 的 M1（离线 WAV 回归）再决定是否继续投入。

### 4.2 分发：App Store 走不通

1. **IP**：指纹库是从 GTA VI 音频派生的，字幕是游戏文本 —— App Review 指南 **5.2.1**（不得使用未经许可的第三方受版权保护素材）几乎必拒。
2. **GPL**：上游是 GPLv3，而 App Store 的 DRM/附加条款与 GPLv3 冲突（2011 年 VLC 因此下架的先例）。自己编译自用完全没问题；公开上架有许可争议。
3. **后台音频**：纯录音用途在 `UIBackgroundModes: audio` 下要过 **2.5.4** 审查，社区反馈两极。

现实路径（按推荐度）：

| 方式 | 成本 | 限制 |
|---|---|---|
| 付费开发者账号 + **ad-hoc** 直装 | $99/年 | 100 台设备/年，profile 1 年，最省心的"自用+送朋友" |
| **TestFlight** 内测 | $99/年 | 构建 90 天过期（约每 80 天重发），内测 100 人免审；外测 1 万人需过 beta 审 |
| 免费 Apple ID + Xcode/AltStore/SideStore | 0 | **7 天**重签，同时最多 3 个 App，iOS 16+ 需开**开发者模式** |
| 企业/MDM | — | 违规，别碰 |
| EU 替代市场 / Web 分发 | — | 需 EU 实体 + 2 年会龄 + 首年 100 万安装，不现实 |

> 另外：**必须有 macOS** 才能出包（Xcode + `xcodebuild`）。没有 Mac 就用云 CI（Codemagic / GitHub Actions macOS runner）。

### 4.3 包体积与 2 GB 资源包

- 基础包 zip 141.1 MiB → 解压约 195 MB；单 App 总解压体积上限 4 GB、单个 Mach-O ≤ 500 MB、**超过 200 MB 会触发"是否用蜂窝下载"提示**（App Store 安装）。
- 警用包 zip **1.87 GiB**，解压后更大；`asCopy: true` 的文档选择会瞬时需要 ≈2 倍空间（zip + 解出来，约 4 GB）。→ 必须**流式解压**（ZIPFoundation），别先整体拷贝；落在 `Application Support` 并 `isExcludedFromBackup = true`（否则 iCloud 备份会被这 2 GB 拖死）。
- 如果上 TestFlight：直接把警用包塞进 App 会超"蜂窝下载"体验阈值，建议保持"App 内导入"这一设计。

---

## 5. iOS 侧需要处理的新问题（Android 上没有）

| 问题 | 处理 |
|---|---|
| 来电 / 闹钟 / Siri / 控制中心打断录音 | 监听 `interruptionNotification` + `mediaServicesWereResetNotification`，重新激活 session 并 `reset()` 引擎（内核已有 `reset()`） |
| 系统 AGC / 降噪破坏音乐信号 | 用 `.record`/`.playAndRecord` + **`.default`** 模式（实测）；或 `.measurement`（更干净但单声道）；**绝不**开 `AVAudioEngine` 的 voice processing I/O（`.voiceChat` 只会更糟） |
| `AVAudioEngine` tap 给的是非交错 Float32 | `AVAudioConverter` → interleaved Float32/Int16，再 `push_interleaved_float()`；内核自己重采样到 11 kHz |
| bundle 只读，`durations.cache.bin` 写不进去 | 缓存改写到 `Caches/`，以 db 文件长度做校验键（原逻辑已如此，改路径即可） |
| 只读 SQLite 在只读文件系统 | `SQLITE_OPEN_READONLY` 不需要写 journal，OK；注意 police 包在容器里要保证不被 iCloud 同步时临时"驱逐" |
| 2.3 GB 单文件 mmap（未验证上限） | 先在 200 MB 基础包上验证；police 包分文件或分开映射；只读映射页不计入 `phys_footprint`，jetsam 压力可控 |
| 持续满载发热降频 | `ProcessInfo.thermalState` → `.serious/.critical` 时把 cadence 从 250 ms 拉到 500 ms（Android 端已有等价逻辑，可照搬） |
| AirPods / 蓝牙麦音质差 | 检测到蓝牙输入时提示用户切回内置麦 |
| 烧屏 | 继续用纯黑背景 + 状态文字渐隐；`isIdleTimerDisabled` 会有轻微耗电与烧屏风险，亮度建议限制 |

---

## 6. 建议的实施路线

| 里程碑 | 内容 | 交付 | 人日 |
|---|---|---|---|
| **M0 先验** | 在 macOS 上用现成 CMake 跑 `GAMESUB_BUILD_HOST_TEST=ON` 编 `test_engine bench_suite`，确认 mmap / 数值 / 性能基线 | 一条可复现命令 + 基线数字 | 0.5 |
| **M1 内核** | `gamesub_core` 静态库 + `gamesub_c_api.h`（opaque handle + `GS_StepSnapshot` 24 字段结构体）+ `.mm` 桥，`xcodebuild -create-xcframework`；写 Swift 单测：喂一段 48 kHz 单声道 WAV → `push` → 循环 `step` → 断言命中 track/位置 | XCFramework + 离线回归测试 | 2–3 |
| **M2 最小闭环** | `AVAudioEngine` 采集 + SwiftUI 极简字幕页（当前句 + 状态），跑通"对着电视出字幕" | 真机可用的 demo | 3–4 |
| **M3 完整壳** | SQLite 仓库、包管理、设置持久化、police 导入（流式解压）、打断恢复、调试面板 | 功能对齐 Android v1.1.1（除多麦） | 6–9 |
| **M4 调优** | 真机增益/静音阈值/灵敏度标定、热降级、功耗、外放距离实测 | 可用度对齐 | 5–10 |

**合计 17–27 人日（≈3.5–5.5 周单人全职）**；如果只要"基础库 + 单麦 + 字幕屏"的 MVP，`M0–M2` 约 **6–8 人日**。

### 备选方案 B：Compose Multiplatform 复用 Kotlin 壳

JetBrains Compose Multiplatform 支持 iOS，理论上可以把 `RecognitionController` + `SubtitleScreen` + `SettingsSheet`（约 1,300 行）搬到 Kotlin/Native，C++ 通过 `cinterop` 吃 `gamesub_c_api.h`。
- 收益：UI/状态机复用率 50–60%，与 Android 版长期同源维护。
- 代价：Kotlin/Native 构建链更重、包体更大（+5–15 MB）、`AVFoundation` 侧仍得写 Swift 或 cinterop、调试体验差。
- 结论：**只在"打算长期双端同源"时选**；一次性自用移植，方案 A（原生 SwiftUI + C++）更稳、更快。

### 为什么不建议"照搬 Compose → 找安卓模拟层/Flutter"
Flutter/iOS 也得自己接 AVAudioSession；`AudioCaptureManager` 的 1,050 行本来就要丢，两边收益都不划算。

---

## 7. 需要你确认的三件事（决定可行性而不是难度）

1. **你的 iPhone 型号 + 你是否接受"单麦"**：基础库电台/音乐/NPC 在单麦下大概率仍可用（Android 低端机就是这么跑的），但弱音量场景会明显差于 Android 的 4 麦波束档。
2. **是否有 Mac / 是否走云 CI**：没有 macOS 就没有 `xcodebuild`，只能用 Codemagic/GitHub macOS runner（免费额度少、单次 30–60 min）。
3. **分发面**：只自己用（免费账号 7 天重签即可，零成本）vs 给朋友用（$99 付费账号 ad-hoc/TestFlight）。

---

## 8. 一句话总结

> 这个项目的"重"全在 Android 采集兼容层和 Compose UI，识别内核与数据是干净的多平台 C++。
> **移植 iOS 不是"能不能"的问题，而是"愿不愿接受丢多麦 + 只能侧载"的问题；MVP 一周多，完整对齐一个半月。**
