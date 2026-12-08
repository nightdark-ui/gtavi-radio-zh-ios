# GTA6 Radio 字幕 · iPad 副屏版（非官方移植）

把 [cuicui-V5/gtavi-radio-zh-android](https://github.com/cuicui-V5/gtavi-radio-zh-android) 的
**离线声学指纹识别内核 + 字幕/指纹数据** 搬到 iPad 上：iPad 摆在电视/音箱旁边当零延迟副屏字幕机，
不联网、不串流、不上传音频。

- **引擎零改动**：原版 C++20 内核（`v1.1.1`）原样编进 App，只把 JNI 入口换成 200 行 C façade。
- **单麦**：iPad 只向 App 暴露 1 个麦克风通道，多麦波束档位在 iOS 上不可用（详见下文）。
- **警用扩展包**：设置里选 `police_pack.zip` → 白名单流式解压 → 约 2 GB 落到
  `Application Support`（已排除 iCloud 备份）→ 接入内核 WVT1/SPF1 精排，112 万条警用变体可识别。
- **云构建**：没有 Mac 也能出包 —— GitHub Actions（macOS runner）构建，产出**未签名 IPA**，
  在 Windows 上用 Sideloadly 用自己的 Apple ID 签名装进 iPad。

> 仅供个人研究/自用。指纹与字幕数据来自上游（GPL-3.0 + Rockstar 游戏素材），
> **不要**指望上架 App Store（版权 + GPL + 后台音频审查三重阻碍）。

> **⚠️ 关于编译验证**：这套代码是在 Windows 环境里「无 Xcode」的情况下写出来的，
> **还没有被真正编译过**。第一次 GitHub Actions 构建大概率会暴露 1–3 个类型/接口小错，
> 把 Actions 日志贴给我，我按报错逐条修。C++ 内核部分是上游原版，风险很低；
> 需要盯的是 Swift ↔ C 桥接和 AVAudioEngine 那几十行。

---

## 目录结构

```
project.yml               XcodeGen 工程描述（无需手写 .xcodeproj）
scripts/fetch_engine.sh   从上游 tag v1.1.1 拉 19 个 C++ 源文件到 engine/vendor/
scripts/fetch_packs.sh    下载 base_packs.zip（141 MiB）解到 Resources/packs/{radio,music,npc}
engine/gamesub_c_api.h    C 接口（替代 engine_jni.cpp 的角色）
engine/gamesub_c_api.mm   Obj-C++ 实现：索引/会话/推流/step/诊断
App/Bridge.h              Swift ↔ C++ 唯一桥接点
App/Audio/AudioCapture.swift   AVAudioEngine 采集 → 单声道交错 Float32
App/Engine/EngineCore.swift    gs_* 的 Swift 封装（音频线程只做无锁 push）
App/Data/SQLiteStore.swift     只读 SQLite（兼容标准/警用两套 schema）+ 时长缓存
App/Data/PackCatalog.swift     bundle 内资源包 + 已导入的 police 包发现
App/Data/ZipReader.swift       极简 ZIP 读取（ZIP_STORED 直拷 / deflate 流式解压）
App/Data/PolicePackImporter.swift  2 GB 警用包导入：白名单、空间检查、原子替换
App/AppModel.swift             会话编排、字幕时间轴插值、中断恢复、包导入状态
App/UI/*                       SwiftUI：歌词式滚动字幕 / 设置 / 调试面板 / 文件选择器
.github/workflows/ios.yml      macOS 云构建 → 未签名 IPA artifact
```

`engine/vendor/` 与 `Resources/packs/` 都不进 Git（`.gitignore` 已配置），由脚本在构建前拉取。

---

## 一、把代码放进你的 GitHub 仓库

本环境没有外网写权限，**无法替你 push**。在你自己电脑上（已装 Git 的话）：

```bash
cd gta6-radio-ios-port
git init
git add .
git commit -m "GTA6 radio subtitles: iPad port skeleton"
git branch -M main
git remote add origin https://github.com/<你的账号>/gtavi-radio-zh-ios.git
git push -u origin main
```

没有 Git 或想省事：在 GitHub 网页新建空仓库 → `Add file → Upload files` 把整个目录拖进去。
推送后 Actions 会自动跑（也可以在 **Actions → iOS Build → Run workflow** 手动触发，
`fetch_packs` 勾选 = 把 141 MiB 资源包打进 App）。

一次构建约 15–25 分钟，产物在 **Actions → 运行记录 → Artifacts → GTA6RadioSubs-unsigned-ipa**。

---

## 二、装到 iPad Pro 11"（没有 Mac 的做法）

**准备**：iPad 上装好「iTunes 驱动」（Sideloadly 依赖）、iPadOS 17.4+、一条能传数据的线。

1. **开启开发者模式**（iOS 16+ 必须）：设置 → 隐私与安全性 → 开发者模式 → 打开 → 重启。
2. **Windows 上装 Sideloadly**（sideloadly.io），USB 连 iPad，把下载回来的
   `GTA6RadioSubs-unsigned.ipa` 拖进 Sideloadly。
3. Apple ID 填你自己的（免费账号即可），点 Start。
   - Sideloadly 会用你的 Apple ID 申请 7 天有效的开发证书并重签；
   - 首次会要求输入 Apple ID 密码 + 双重认证验证码。
4. iPad 端信任证书：设置 → 通用 → VPN 与设备管理 → 你的 Apple ID → 信任。
5. 打开 App，允许麦克风。

> **免费 Apple ID 的限制**：证书 **7 天过期**，到期后 App 打不开，需要重跑一次 Sideloadly；
> 同时最多 3 个自签 App。想省事就买 $99/年 的 Apple Developer Program：
> 用付费账号可以把有效期做到 1 年，或者走 TestFlight（内测 100 人、构建 90 天）。
> 付费账号也能让 Actions 直接签好 IPA（把 .p12 + mobileprovision 存成 Secrets，
> 加一步 `security import` + `xcodebuild archive -exportArchive`），这一步本仓库未内置。

---

## 三、为什么能这么改（移植关键点）

| 原 Android 实现 | iOS 版做法 | 结论 |
|---|---|---|
| `engine_jni.cpp`（14 个 JNI 函数） | `gamesub_c_api.mm` + `gamesub_c_api.h` | 200 行，逻辑 1:1 |
| `AudioRecord` + 8 级探测/黑名单/崩溃哨兵（1,050 行） | `AVAudioEngine` tap（约 150 行） | Android HAL 垫片全部不需要 |
| 4 通道内置麦 + GCC-PHAT 波束 | 单声道喂进去，`MicArrayDsp` 自动只产出 Ch0 | **能力降级**，见下节 |
| assets → filesDir 复制 195 MB | 资源包直接躺在 App bundle，`mmap` + 只读 SQLite | 省一次 195 MB 复制 |
| Compose UI（约 750 行） | SwiftUI（约 600 行） | 居中歌词 / 3.5s 隐藏 / 防烧屏渐隐全保留 |
| `SystemClock.elapsedRealtime` | `ProcessInfo.processInfo.systemUptime` | 单调时钟 |

内核之所以能原样编：`fp_index.cpp` / `conversation_engine.cpp` 里本来就有
`#ifdef _WIN32` / `#else` 两条路，`#else` 是纯 POSIX `open/fstat/mmap/madvise`；
JNI 只出现在 `engine_jni.cpp` 一个文件里；`CMakeLists.txt` 本身还支持非 Android 宿主构建。

---

## 四、iPad Pro 11" 的字幕适配

- **自动字号**：`宽 × 4.6%`，11 寸横屏（1210 pt）约 **55 pt**，CJK 约 19 mm 高；
  分屏 / Stage Manager 窗口变窄会自动缩小；可在设置里改成手动 24–96 pt。
- **句内自适应**：最多 3 行，超出按 `minimumScaleFactor 0.6` 收缩，不会顶出屏幕。
- **居中歌词式**：当前句 1.0 不透明 + 1.0 缩放，前后句 0.42 / 0.20 / 0.12 渐隐并缩到 0.94；
  字号按 `宽 × 6%` 留边。
- **手动翻看**：上下拖动回看，松手 1 秒自动滚回当前句（与 Android 版一致）。
- **防烧屏**：无字幕时居中状态文字 3.5 秒后渐隐到**纯黑**；HUD 3.5 秒无操作自动隐藏；
  `isIdleTimerDisabled` 保持屏幕常亮。

---

## 五、警用扩展包（2 GB）

**先把 zip 弄进 iPad**，三种都可以（没有 Mac 也不卡）：

1. **Windows + iTunes 文件共享（最稳，推荐 2 GB 大文件）**：App 已开 `UIFileSharingEnabled`，
   iTunes → 设备 → 文件共享 → 选「GTA6 字幕」→ 把 `police_pack.zip` 拖进 Documents。
2. **iCloud 云盘**：Windows 浏览器登 iCloud 网页版 → 上传到 iCloud Drive →
   iPad「文件」App 里等它下载完。
3. **iPad 直接下载**：Safari 打开上游 Release（或 README 里的夸克网盘分流）下载。

然后 App → 右上角齿轮 → **警用电台 · 导入 police_pack.zip** → 在文件选择器里选中它：

1. 读中央目录 → 只挑白名单 8 个文件（`manifest.json` / `fp_index.bin` /
   `subtitles.sqlite` / `dct.entries.bin` / `dct.packets.bin` / `spectral.*`）；
2. 按 1 MB 分块写 `packs/police.importing/`（ZIP_STORED 直拷，deflate 走 Compression 流式）；
3. 校验 manifest / 必需文件 → 原子 `move` 成 `packs/police/`（同卷 move 是原子的，不会留半个包）；
4. 完成后自动 `enablePolice = true` 并重载会话；首次加载会扫 112 万轨时长并写
   `durations.cache.bin`（约 2~4 秒），之后秒开。

- 空间：解包后约 2.0–2.3 GB，导入前要求可用空间 ≥ 总量 + 300 MB。
- 全程不占内存（流式）、可切后台；`isIdleTimerDisabled` 保证屏幕不熄。
- 剔除：设置里「删除扩展包」一行清空（约释放 2.3 GB，同时关闭开关并重载）。

---

## 六、已知缺口 / TODO

1. **多麦阵列档位不可用**：iOS 内置麦单通道，`AVAudioSessionMode.measurement` 也强制单麦。
   实际识别水平 ≈ Android 的「单麦兜底档」，弱音量远距离会明显差于安卓 4 麦波束。
2. **ZIP64 未支持**：`ZipReader` 只处理经典 ZIP（单文件 < 4 GB、条目 < 65535）；
   上游 1.87 GiB 包没问题，将来若换 zip64 需补。
3. **解压不做 CRC 校验**：靠文件大小 + `manifest.json` + 后续 `fp_index` magic 兜底
   （`gs_index_open` 会校验 `GSFPIDX1`，坏包会在加载阶段报错而不是中途崩）。
4. **未做 Dynamic Type**：副屏场景按屏幕宽度定字号，系统无障碍字号不生效（可在设置里手动调）。
5. **bundle 内基础包不写时长缓存**：只读目录写不进去；5k/798/35k 轨扫一遍 0.1–0.5 秒，可忽略。

---

## 七、调参入口

| 想改什么 | 改哪里 |
|---|---|
| 步进频率（默认 400ms） | `Settings.stepInterval` |
| 灵敏度映射 | `Settings.engineSensitivity`（0 极限 / 1 均衡 / 2 省电 → 内核 2/1/0） |
| 静音阈值、增益上下限 | `Settings.swift` 默认值 + `SettingsView` 滑杆范围 |
| 自动字号系数 | `SubtitleMetrics.autoBase`（`0.046`） |
| 前后句透明度 | `CueRow.rowOpacity` |
| 警用包导入大小上限 | `PolicePackImporter.allowedFiles` / `ZipReader` |
| 识别 tier 阈值 | 不要改 Swift，改 `engine/vendor/recognition_session.cpp`（与 Android 版同一份） |

---

## 八、许可与致谢

- 识别算法、指纹库、双语字幕全部来自上游
  [liusihang/Veyra-LocalizationPlus](https://github.com/liusihang/Veyra-LocalizationPlus)（**GPL-3.0**）
  与 [cuicui-V5/gtavi-radio-zh-android](https://github.com/cuicui-V5/gtavi-radio-zh-android)。
- 本仓库只包含 iOS 壳层（Swift/Obj-C++）与构建脚本；`engine/vendor/` 的源码在构建时从上游按 tag 拉取。
- GPL-3.0 与 App Store 的分发条款存在冲突（VLC 2011 年因此下架），请仅自用/小范围测试。
