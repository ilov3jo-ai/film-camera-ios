# Lueur（原生 iOS 胶片相机，原名 Lumen Film）

> © 2026 Shengli Fu，保留所有权利。本仓库公开仅用于代码托管与云端构建，不是开源项目，不授予任何许可；未经书面许可，不得复制、修改、分发或上架。内置风格为独立创作的色彩模拟，与各相机、镜头及胶片品牌无关。详见 LICENSE。

Swift + SwiftUI + AVFoundation + Metal/CoreImage，iOS 17+，为 iPhone 16 Pro 优化。
实时取景即胶片效果，所见即所得；拍照 HDR + 最高像素（主摄 4800 万）+ 真 Live Photo。

## 功能

- **相机模拟**：诺基亚 808（浓郁/自然）、哈苏 X2D（HNCS/人像）、
  iPhone 5 古早（暖黄/清透）、理光 GR（正片/负片）、佳能（标准/人像/风光）。
  六点菜单上拉展开三级详情；原片开关一键关模拟直拍。未找到可合法再分发的
  官方/可靠开源相机 LUT，内置为精细曲线+矩阵近似（强度克制），
  可替换为开源 `.cube` LUT（见下），名称仅作风格指代。
- **质感调节**：颗粒（中间调最明显，模拟卤化银）、halation 高光红晕、暗角、
  漏光、日期戳、胶片总强度，全部实时预览。
- **HDR**：`photoQualityPrioritization = .quality` 开启系统 Smart HDR / Deep Fusion。
- **4800 万像素**：自动选支持最高 `maxPhotoDimensions` 的 format 并以最高分辨率拍照，
  顶栏显示实际尺寸（如 8064×6048 · 48MP）。
- **Live Photo**：真支持，静态图与配对视频都套同一胶片管线后成对存入相册，长按可动。
- 前后摄像头、闪光灯（关/开/自动）、点击对焦测光、曝光补偿滑杆、双指变焦。
- 相册导入照片套用当前胶片并保存。

## 路线 A：云端编译 + 侧载（没有 Mac 用这个）

### 1. 推到 GitHub 触发编译
1. 在 github.com 注册/登录，新建一个仓库（Public 或 Private 都行，Private 的 Actions 免费额度也够用）。
2. 把本工程所有文件上传到仓库根目录（网页端 Add file → Upload files，
   注意 `.github/workflows/build-ipa.yml` 这个隐藏文件夹也要传上去；
   网页上传容易漏隐藏文件夹，推荐用 GitHub Desktop 推送整个文件夹）。
3. 推送后打开仓库的 **Actions** 页，会看到 "Build unsigned IPA" 自动运行
   （macos 云端机器上 `xcodebuild` 无签名编译）。也可以点 Run workflow 手动触发。
4. 跑完点进这次运行，在底部 **Artifacts** 下载 `FilmCamera-unsigned-ipa`，
   解压得到 `FilmCamera-unsigned.ipa`（未签名包）。

### 2. Windows 用 AltStore 签名安装
1. 在 Windows 上安装 **iTunes（非 Microsoft Store 版，苹果官网下载）** 和
   **iCloud（非商店版）**，这是 AltStore 的硬性要求。
2. 下载安装 AltServer（altstore.io），用数据线连 iPhone，信任电脑。
3. 点任务栏 AltServer 图标 → Install AltStore → 选你的 iPhone，
   输入你的**免费 Apple ID** 登录（AltStore 用它做个人签名，不收费）。
4. iPhone 上：设置 → 通用 → VPN与设备管理 → 信任你的 Apple ID 开发者证书。
5. 打开 AltStore App → My Apps → 左上角 + → 选下载好的 `FilmCamera-unsigned.ipa` 安装。
6. 首次打开Lumen Film，按提示允许相机和相册权限。

### 3. 7 天重签（免费账号的限制）
免费 Apple ID 签名的 App **7 天后过期**打不开。解决办法：
- 保持电脑开着 AltServer、手机和电脑同一 Wi-Fi，AltStore 会自动续签；
- 或每 7 天内打开 AltStore 点 Refresh 手动续签（不用重装，数据不丢）。
- 免费账号同时最多装 3 个侧载 App。

### 备选：SideStore
SideStore 是 AltStore 的分支，可在手机上通过本地 VPN 自续签，不用电脑常开。
安装比 AltStore 多一步配对文件，适合不想开电脑的人，官网 sidestore.io 有教程。

## 路线 B：有 Mac 用 Xcode 直接编译
1. 打开 `FilmCamera.xcodeproj`（已手写好，无需 XcodeGen；
   `project.yml` 是给 XcodeGen 用户的可选配置）。
2. 选中 FilmCamera target → Signing & Capabilities → Team 选你的 Apple ID
   （免费个人团队即可，同样 7 天有效），Bundle ID 如冲突改成自己的。
3. 连 iPhone，选真机运行。相机功能必须真机，模拟器没有摄像头。

## 添加开源 .cube LUT（色彩更准）
把 LUT 文件按 `FilmCamera/LUTs/README.txt` 的命名（如 `Nokia808Vivid.cube`、
`RicohGRPositive.cube`、`CanonStandard.cube`）准备好，二选一：
- 放进工程 `FilmCamera/LUTs/` 后重新编译（Xcode 里需把 LUTs 文件夹拖入工程，
  选 Create folder references）；或
- 装好 App 后用「文件」App 放进「我的 iPhone > Lumen Film > LUTs」，重启 App 生效。
有 LUT 的风格自动改用 LUT 定色，颗粒/halation 等质感层仍叠加。

推荐来源：
- RawTherapee Film Simulation Collection（HaldCLUT，需转 .cube）：
  rawpedia.rawtherapee.com/Film_Simulation
- t3mujinpack（现成 .cube）：github.com/t3mujin/t3mujinpack

## 开源致谢与许可证
- **spektrafilm**（GPL-3.0）：光谱级物理胶片模拟，本工程借鉴其
  「特性曲线 + 颗粒 + halation」思路，未复制其代码。
- **Lumière**（GPL-3.0）：卤化银颗粒统计建模，颗粒亮度加权思路来源。
- **RawTherapee Film Simulation Collection**：CC BY-SA 4.0，
  使用其 LUT 时需署名且相同方式共享。
- **t3mujinpack**：MIT。
- 本工程代码为原创实现，胶片名称仅作风格指代。

## 已知限制
- 4800 万像素 + Live Photo 同时开启时，部分机型系统可能自动降分辨率，
  以顶栏/成片实际尺寸为准。
- 胶片处理 48MP 大图需要几秒，保存时有「冲洗中」提示。
- 免费签名 7 天过期，见上文重签说明。
