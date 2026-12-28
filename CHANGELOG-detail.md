# Lumen Film 版本介绍

## 1.0.2（2026-12-28，续批十一至三十三合并，本批 54 项）

续批十一（GPT 源码审查 P0/P1，待冒烟+真机）：
1. Live 后 1.5 秒帧不再被阻断：按下时不关环形门控，+1.55 秒冻结快照后才关门控合成；静图按下瞬间物化拷贝；环形间隔 0.04→1/30 真 30fps；writer/pool/timing/copy 错误全记 BootLog。
2. still-image-time 改独立定时元数据轨道（AVAssetWriterInputMetadataAdaptor，mdta 标识、值 -1、PTS=按下偏移），顶层同名项删除，导出透传保留定时轨道。
3. 4K120 帧率硬筛选：区间不包含目标 fps 的 format 直接出局，无合格者 supported=false 明示且录制拦截，不静默降级冒充。
4. HDR 模式拆分 SDR/HLG/Dolby Vision 8.4：声明 HLG 须 format 真支持 HLG_BT2020，DV 还须 10-bit，isVideoHDRSupported 单独为真不声明；HDR 元数据插入只给 DV。
5. Live 震动 sensoryFeedback 与 generator 双路触发（设置开关控制），按下即震。

续批十二（Fu 2026-12-28 光圈改回，待冒烟+真机）：
6. 曝光按钮改回光圈按钮：照片档快门左侧 ƒ 钮（开虚化显示 ƒ 值变橙），点按呼出光圈横滑杆 ƒ/1.4/1.8/2/2.8/4/5.6/8/11/关（对数刻度档位吸附+触感），双击面板关闭虚化；EV/ISO/快门三杆曝光面板整删，点按对焦只对焦不再呼出曝光条。
7. 光圈景深虚化管线恢复（best effort）：ƒ<16 时 photoOutput/settings 层按支持性开深度/人像抠图/语义 person 交付（关时恒关不占资源），回调提取视差深度与 matte 同方向/镜像变换随 CapturedPhoto 传递、裁切同步；FilmProcessor 成片掩膜虚化（抠图优先保主体、无抠图视差远景虚，半径/强度随 ƒ 对数缩放，掩膜羽化防硬边，颗粒前虚），预览不虚化保原生取景；原片直通仅光圈关时。设备不支持深度/抠图时成片不虚化（BootLog aperture aux 记录）。

续批十三（Fu 光圈完整规格，待冒烟+真机）：
8. 光圈档位 ƒ/1.4/1.8/2/2.8/4/5.6/8/关（删 ƒ/11），ƒ/8 轻微虚化；实时预览虚化：Vision 前景实例分割（人物/静物/宠物主体）约 8fps 后台跑 512 宽小图缓存掩膜，预览低清双层散景虚化，不加 DepthDataOutput 不碰采集管线（4K120/Live/RAW 不受影响），掩膜过期自动不虚防错位。
9. 点按焦平面：成片用系统视差深度采样焦点邻域视差，同深度清晰、前后景按深度差渐虚，容差随 ƒ 增大景深变深；无焦点抠图优先、无抠图远景虚；双层散景+掩膜羽化防硬边/白边。静物靠真实深度不只人物分割。
10. 拍后重调：深度/抠图降采样 PNG+拍摄 ƒ/焦点存 APP 相册同基名 .depth.json sidecar（删除一并清、不导出系统相册）；编辑页读回可重调光圈（参数面板 ƒ 滑杆），无 sidecar 明示「无深度数据，光圈不可调」不假装；编辑保存再存 sidecar。
11. 对焦曝光小太阳恢复：点按对焦焦点框右侧竖滑杆调曝光补偿（原生式），双击归零，3.5 秒自动藏，拖动续时。

续批十四（专业景深引擎深化，待冒烟+真机）：
12. 连续深度场多层散景：视差经光学模型 CoC∝f²/N·|d-df|（等效焦距 EXIF 读回、焦平面视差点按采样或 matte 主体区估计、景深容差随 ƒ 增大）生成连续弥散圆场，4 层分带合成（半径随带 CoC、最大层圆盘散景高光成圆斑），不同距离虚化连续变化，不再主体/背景二值掩膜整图模糊；ƒ/8 轻虚、主体越远背景虚化越弱合光学。
13. 边缘引导+前景遮挡：CoC 场经 CIGuidedFilter 以原图引导精修贴合发丝/肩部边缘，再叠 matte 主体保护压 CoC 防穿透光晕；合成先背景层后前景层，前景权重腐蚀收缩，前景散景不漫过主体。
14. 非破坏 sidecar v2：存拍摄原文件（光圈开时）+深度（视差按最大值归一化存、读回乘回真实值，旧版 ×2.2 兼容）+抠图（不再缩放饱和）+光学参数（ƒ/焦点/等效焦距）；编辑保存原图深度原样带回。预览 matte 伪 CoC 走同一分层合成，ƒ 强弱与成片相对一致。

续批十五（景深定点修复，待冒烟+真机）：
15. 语义 matte 正确配置：MatteType 无 .person，改启用设备 available 的 hair/skin/teeth/glasses（sky 不启用、光圈关恒空、不支持自动降级），settings 恒为 output 已启用∩available 子集；portrait/语义 matte embeds 恒关（深度 embeds 关时 portrait 嵌入默认开可能被系统校验连带关交付）。回调语义 matte 取最大值并入 portrait 主体保护补发丝/皮肤/眼镜边缘，无 portrait 时仅深度路径作保护、不单独成掩膜误虚身体。
16. 深度/matte 方向对齐：辅助图与照片同为存储方向，回调统一 applyingExifOrientation 转正（旧版 EXIF=6/8 时 matte 横置拉伸错位），EXIF=1/缺失走原兜底/镜像不双转；掩膜对齐成片宽高比不一致时居中裁切再缩放，不非等比拉伸。BootLog 记录 semanticMerged 与深度/matte/照片尺寸。
17. 预览分割与锁：前景实例分割/人物分割错误与无实例分开处理（抛错记一次日志后降级、无实例正常降级），defer 嵌套锁保证 unlock 必执行不重复解锁。VideoHDRMode 为项目自定义枚举已注明，timing API 官方签名复核无误。

续批十六（景深阶段二/三，待冒烟+真机）：
18. 成片 Vision 主体兜底：无真实深度且无 Portrait Matte 时，成片此前直接返回原图（预览有虚化、成片没有）；现对成片原图跑 Vision 前景实例分割（人物/静物/宠物通用），失败/无实例降级人物分割 accurate，两套 API 不混用。真实深度/系统抠图优先，有则不重复分割。
19. 遮罩不冒充深度：Vision 结果只作主体遮罩，虚化强度封顶 0.62、散景半径封顶真实深度路径的 65%，保护区微膨胀约长边 0.08% 防吃边，CoC 仍经 guided filter 边缘精修+4 层分带合成；覆盖率 <2% 或 >92% 拒绝，分割失败/无主体返回原图照常保存，不阻塞拍摄。
20. 性能隔离：兜底只经 visionDepthFallback 显式开启（拍摄成片+编辑渲染/保存），Live 合成/视频逐帧/样片/缩略图默认关不逐帧跑 Vision；1280 长边小图分割、串行队列单飞、内容指纹单条缓存（编辑反复渲染不重复分割，失败也缓存）。BootLog 记录 final subject mask source/coverage。

续批十七（Fu 2026-12-28 视频打开闪退，待冒烟+真机）：
21. 视频打开闪退防御（头号嫌疑）：纯视频原生管线已卸下 videoOutput，但 applyVideoFormat 仍给卸下输出硬设 HDR 10-bit 预览像素格式（videoSettings），卸下/不支持的像素格式硬设抛 NSInvalidArgumentException；SDR 时恒 BGRA 无变化不下发所以此前不崩，HDR 选中后才触发。现预览像素格式统一走安全下发：输出不在会话内或格式不在 availableVideoPixelFormatTypes 内跳过记 BootLog，纯视频预览走预览层不消费帧无损，回照片/Live 重新挂上补设。同类隐患一并守：卸下 videoOutput 不再设 deliversPreviewSized、卸下 photoOutput 不再设 isLivePhotoCaptureEnabled/不读 maxPhotoDimensions 与 Live/RAW 能力、视频档换镜头跳过拍照 format 探针（不再写卸下输出 maxPhotoDimensions）。
22. 格式不支持不再留非法会话：帧率硬筛选无合格者仍 supported=false 明示且录制拦截，但选安全预览 format（420、尺寸最接近、sRGB 优先）把会话置于合法状态，不再把 48MP 拍照 format 与 movieOutput 一起 commit；无安全 format 时 HDR 状态清零明示。BootLog 记录 safePreviewFallback 与 supported。
23. 切视频其余异常面收紧：变焦钳进新 format 的 videoMaxZoomFactor（大变焦切 4K120 等上限更低 format 不残留越界 zoom，UI 倍数同步回落）；HDR 自动调整开关只在 format 真支持 HDR 时触碰；色彩空间只在变化时下发；sessionPreset 只在变化时改；movieOutput canAdd=false 记日志不硬加；原生预览层方向连接缺失/未启用/不支持时跳过不硬设。
24. 录制设置键收紧：连接未启用或 movieOutput 不在会话时不下发编码设置；HEVC Main10 profile 只给杜比 8.4（纯 HLG 8-bit 硬下发 Main10 会抛异常），纯 HLG 只下发 HLG 色彩属性不冒充杜比；其余键仍逐键查 supportedOutputSettingsKeys。setPipelineMode 全程 BootLog（进入/提交前/提交后 outputs 与 supported），真机若仍崩可按日志定位卡在哪一步。

续批十八（GPT 审查 P0 崩溃/竞态/闭环，待冒烟+真机）：
25. Live 环形音频加锁：liveRingAudio 的 append/removeAll（音频回调）、filter 快照（captureLivePhoto 合成前）、removeAll（clearLiveRing）统一 stateLock 保护，并发读写不再竞态崩溃。
26. 跨线程共享状态快照化：帧/音频回调不再逐字段直读会话队列写的 queueVideoHDRActive/currentPosition/queueMirrorFront/previewMirroredByConnection/queueFrontLandscapeSim/queueVideoMode/queueLiveMode/queueVideoFormat，改读不可变 FrameState 快照（会话队列在模式/格式/HDR/镜像/镜头/横图变更处整包发布）；apertureValue/captureAspect 改锁保护 backing（主线程写、会话/Live 队列读）；toggleRecording 停录派发会话队列，不再主线程直调 movieOutput.stopRecording。
27. live-edit- 临时文件清理：编辑保存成功、取消/退出（保存进行中不删）、相册读图失败三处显式删除临时配对视频，clearCache 清理范围显式含 live-edit- 前缀，反复编辑不再累积占空间。
28. 保存闭环三修：AppAlbum.saveAsync 与 PhotoSaver.AppAlbum.saveAsync 补 depthSidecar 参数透传（异步保存不再丢光圈深度 sidecar）；exportToSystem 与 delete/save 互斥——锁内先把主图+配对 MOV/DNG 快照复制到临时目录，释放锁后用快照导出（async 不整段持锁跨 await），并发删除/批量导出不踩文件，快照导出结束清理；embeddingMetadata 短路条件补全（相机/镜头/ISO/光圈/快门/MakerApple 全齐才跳过重编码，缺任一项只补缺失不覆盖）。

续批十九（GPT 视频崩溃四步，待冒烟+真机）：
29. 视频懒加载+守卫校验：新增 videoPipelineReady 就绪标志与管线代次，点击视频先占位（UI 显示「视频准备中…」、不绑定原生预览层、录制明示准备中），会话队列完成输出挂载/format/commit 后校验 device/输入/movieOutput/视频连接齐全才发布就绪；冷启动直点视频（未 configure）触发异步 start，configure 完成时按 queueVideoMode 一并挂 movie 输出并发布就绪；快速连切模式/格式凭代次丢弃旧完成回调，就绪态不串档。切视频格式同样先占位后校验。
30. 切档重配收敛：退出视频 reconcile 不再 forceSearch；reconcile 在 wantLive=false（照片档 Live 已取消定版）时走快速定版直接 commit 发布，绝不跑最高 54 次探针搜索占会话队列拖黑预览；卸下 photoOutput/视频档/未配置时 reconcile 直接跳过不读卸下输出状态。
31. 播放器与预览层销毁顺序：相册 Live 播放停止改为 pause→解绑 currentItem→撤播放层→置空 player；原生视频预览 dismantle 时先解绑 previewLayer.session 再回收视图；录制临时文件保存/失败/无权限各路径均清理（saveVideo defer 删除复核），clearCache 前缀含 video-/live-edit- 复核。
32. 观察性日志：setPipelineMode deferred、videoPipeline ready 校验明细（inputs/movieInSession/连接 enabled/代次）、videoFormat committed、record blocked/aborted 原因、movie didFinish 文件大小与 error 全记 BootLog，复现时可定位卡在建输入、挂输出、连接还是写文件。

续批二十（GPT 清单 P1/P2+液态玻璃，待冒烟+真机）：
33. FilmProcessor 单槽位缓存升级小 LRU（容量 4）：HDR gain map 登记按基底尺寸分键、成片输入/输出配对按输出对象身份分键、成片 Vision 主体掩膜按内容指纹分键；并发渲染/后台保存/多图交替编辑不再后一次覆盖前一次串图，登记 nil 只清同尺寸防无 HDR 图串用上一张 gain map。
34. 相册信息卡按需读元数据：PhotoInfo 改 CGImageSourceCreateWithURL 只读 EXIF/gain map 存在性，不再 Data(contentsOf:) 整张 24/48MP 原图进内存，左右滑内存不抖；参数/设备/时间/位置/滤镜统一走 PhotoSaver.ShootingInfo 解析（新增 URL/source 两入口），与编辑/水印/导出同一口径。批量导出 exportSelectedToSystem 标 @MainActor，toast/进度/选中集全主线程更新，await 挂起不阻塞 UI。
35. 死代码清理+直通放宽：照片档 Live 探针整删（最高 54 次 format 搜索、probeFinalConfiguration、麦克风挂载/权限请求、防抖重申、applyFormat 逐候选试 Live），reconcile 只做仍需要的定版（像素档 format 应用/回退、ProRAW 同步、质量优先、Live 恒关、连接方向）；深度/抠图交付配置从旧探针抽出 configureDepthDelivery 保留，拍照前每次 reconcile 按当前光圈刷新，光圈景深不受清理影响。编辑原片直通不再要求 sharpeningEnabled，关过锐化切回原片不无谓重编码。
36. 液态玻璃按钮组：新增 LiquidGlassContainer（iOS 26 GlassEffectContainer、旧系统透传），只包顶栏/底栏/变焦浮层/相册顶底栏/看图 chrome/编辑顶栏按钮组（spacing 小控融合距离），顶栏按钮补 interactive glassEffect；不包主界面/取景/快门（原生环不变形）/相册网格角标（性能红线），旧系统 ultraThinMaterial 兜底不变。
续批二十一（滤镜管线加固+按 --check 数据调色，待冒烟+真机）：
37. CubeLUT 滤镜缓存有界化：无界字典改容量 16 小 LRU（内置 13 款常驻），缓存键改解析时全数据 FNV-1a 稳定指纹（旧 head/tail hashValue 跨进程不稳定），同名 .cube 替换必换模板不串旧色彩，导入再多不无限占内存。
38. HDR gain map 几何对齐+编码契约显式化：renderHEIFData 前 gain 宽高比与基底不一致时居中裁 gain 对齐（不非等比拉伸、保留原分辨率与 properties）；新增 renderEncodedData 明示 HEIF/JPEG 返回契约，MarkExportRenderer 改走它，尺寸归一化遇 HEIF 原样返回绝不转 JPEG 丢 gain map（落盘层 AppAlbum 按魔数 .HEIC 分流复核无误）。
39. bake_luts.py 加固（不改色彩口径）：load_cube 严格校验尺寸/行数/DOMAIN/有限值抛带路径 ValueError（旧裸 assert）；DEFAULTS 与 FilmStock.defaultStrength 解析一致性校验防漂移；理光正片中性轴单调/中灰门禁；HSV 极端色块饱和钳制防色相跳变；--lut-dir/--out-dir/--check-only 参数化，不再写死输出路径。
40. 按 lut-check 数据调色重烘 13 款 .cube：P9 鲜艳少死黑（曲线 k 0.38->0.30+黑位微抬、红/橙饱和提、明度回收，标准档不变）；富士 CN 绿偏移回收（增量 +26->+13°，实测绿 +32->+27°）；5s 古早蓝少青（蓝带 -10->-4°，实测蓝 -20/-14->-17/-10°）；808 自然暖绿、5s 清透冷蓝、哈苏 HNCS 亮净三者拉开（默认两两 ΔE 最接近对不再含此三者）。

续批二十二（Fu 2026-12-28 Live 静图信息对比原生，待冒烟+真机）：
41. Live 静图 EXIF/格式对齐原生：根源三处——等效焦距 Double 小数写进 SHORT 型 FocalLenIn35mmFilm 被 ImageIO 写成 65535 哨兵、物理焦距 FocalLength 误写等效值、镜头名用 localizedName 只剩 Back Camera；且静图来自视频帧无 gain map，renderHEIF 返回 nil 后回退 JPEG（原生 HEIF）。现等效焦距取整 Int（基础档主摄 24/超广 13/前置 23 按 FOV 推算吸附、乘变焦）、FocalLength 写物理焦距（主摄 6.765mm 等按镜头裁切比换算）、LensModel 按原生格式拼「iPhone 16 Pro back triple camera 6.765mm f/1.78」（前置 TrueDepth、非 Pro 双摄，缺值回退 localizedName 不拼假名），视频 lens_model/等效焦距同口径；embeddingMetadata 拍摄参数键以 captureMetadata 权威覆盖渲染文件自带错值，焦距哨兵/超界清洗删除、SHORT 键整数化，导出直通与短路均加焦距合理性检查（旧成片导出也清洗），相册信息卡超界焦距不显示。Live 相机静图（点按/长按）无 gain map 改 SDR HEIF 编码保存（CapturedPhoto.isLiveCameraCapture 标识、水印画进基底、失败回退 JPEG 不丢照片），落盘/导出按魔数 .HEIC；像素数仍为视频帧尺寸（4K 帧裁 3:4 约 6MP），不放大冒充原生 24MP 照片静图。

续批二十三（Fu 2026-12-28 视频仍闪退深查，待冒烟+真机）：
42. 视频入口异常面再收紧：applyConnectionSettings/applyStabilization 只触碰会话内输出的连接（纯视频卸下的 photo/video 连接不再硬设旋转/镜像/防抖，与卸下输出硬设 videoSettings 同类嫌疑），值相同不重复下发；setPipelineMode 改先卸/挂输出收敛管线再切 sessionPreset（旧顺序 48MP format+大输出挂着切 .inputPriority 组合提交），分步 BootLog step=outputs+preset 定位卡点；applyVideoFormat 的 activeFormat/帧时长/HDR 开关相同不重复下发，applyManualExposure 已连续自动时不重复锁设备重置曝光；configure 不再禁用 photo 连接（isEnabled=false 重挂残留）；原生预览层旋转要求连接 isActive；底栏整组撤 GlassEffectContainer 排查变量（按钮自身玻璃不变）。若仍闪退，BootLog 最后一条 setPipelineMode step/apply/commit 即定位段。

续批二十四（Fu 2026-12-28 液态大玻璃没实现，待冒烟+真机）：
43. 液态大玻璃真落地：根因是面板/抽屉/菜单卡玻璃下垫了 appPanel 半透明底（深色黑雾 72%）、选中态实色白/橙填充，glassEffect 折射被盖住只剩小按钮一点玻璃。现新增 LiquidGlassSurface 大玻璃面（regular 玻璃铺满整面、拍摄/编辑恒深色 scheme、玻璃下不垫底色）：顶部 Dock 整条、底部 Dock（快门行+模式行整块，快门本体仍原生环）、六点面板、胶片抽屉、顶栏菜单卡、格式卡、引导卡、占位卡、光圈/曝光浮层、变焦胶囊、编辑顶 Dock/面板/底 Dock、相册多选 Dock 全换大玻璃面。LiquidGlassModifier 加 tint：选中/主操作改落日橙染色玻璃（分段、预设、模式、变焦、质感、样片相机/风格、外观、画幅、编辑页签、完成/保存/导出/编辑等实色胶囊全换），未选中普通 interactive 玻璃，旧系统 material+染色兜底。主场景 GlassEffectContainer（spacing 6 小融合距离）+ glassEffectID 形变：顶栏按钮↔菜单卡同 id 互斥、六点↔面板、选中模式/变焦/预设/编辑页签染色玻璃滑动形变。顶栏按钮打开态橙染色玻璃（删打开态底衬）、光圈/六点激活橙染色、录制指示/引导跳过/设置行/导入 LUT/重置参数等无玻璃按钮补玻璃；风格缩略图与色彩卡是图片本体不套玻璃（选中落日橙环+勾）。取景高度随 Dock 增高回收，不压快门。

续批二十五（Fu 2026-12-28 对焦曝光原生式，待冒烟+真机）：
44. 对焦曝光改原生小太阳：对焦框改原生黄色方框+四边中点内 tick（旧橙色圆角框）；框右侧大竖条玻璃胶囊滑杆整删，改小黄太阳图标（无轨道无胶囊，透明命中区放大好拖），上下任意行程拖动调曝光补偿（上亮下暗、约 160pt 走满设备限位、太阳跟手移动松手回中、曝光保留），双击太阳归零，3.5 秒自动藏、拖动续时不藏。

续批二十六（Fu 2026-12-28 红圈可拖，待冒烟+真机）：
45. 变焦胶囊与模式胶囊改可拖液态选择器：落日橙染色玻璃 thumb 跟手横移（iOS 26 interactive glassEffect 触摸形变+glassEffectID 形变），跨档轻震，松手弹簧吸附最近档，点按任意档照常生效（DragGesture minimumDistance 0 统一处理）。变焦跨档即时 setDisplayZoom 切倍率，未拖时 thumb 按当前倍率对数插值跟随捏合连续变焦；模式拖动中只移动 thumb 不反复重配会话，松手吸附后才 switchMode 切管线，录制/合成中拖到别档松手走原拦截提示不硬切。

续批二十七（Fu 2026-12-28 放大液态气泡，待冒烟+真机）：
46. 变焦/模式胶囊拖动改放大液态气泡（Fu 截图式）：按下 thumb 弹簧展开大号透明玻璃圆泡（变焦 86pt/模式 94pt，iOS 26 Glass.clear interactive 真折射，LiquidGlassModifier 新增 clearGlass），泡内当前档标签放大显示（倍率 24pt/模式 22pt 落日橙）+边缘青/品红/黄色散描边模拟透镜彩边；拖动气泡跟手横移、跨档轻震（变焦即时切倍率、模式松手才切管线不变），原 thumb 与当前档小标签拖动中退淡防重影，松手气泡收缩消失并吸附最近档。模式气泡泡心略上抬不压屏幕底；旧系统降级磨玻璃+描边、放大标签保留。气泡纯视觉层 allowsHitTesting 关，不抢胶囊拖动手势。

续批二十八（Fu 2026-12-28 界面一塌糊涂回退，待冒烟+真机）：
47. 界面回退紧凑原生布局：整屏 GlassEffectContainer 与顶/底/编辑/相册巨型玻璃 Dock 整删，玻璃只留按钮/胶囊/面板，顶栏按钮改小胶囊、照片档设置靠右；控制面板与胶片抽屉限高 640 可滚动、打开时底栏完全隐藏，导入 LUT 区不再与快门/模式行重叠溢出；变焦/模式 thumb 改中性灰圆+选中橙字（染色玻璃融合吞标签的橙色团消除），标签 zIndex 置顶恒可见；拖动气泡 86/94pt 缩至 64pt 不再压快门；面板玻璃加深色衬底保可读。

续批二十九（Fu 2026-12-28 4K120 慢动作，待冒烟+真机）：
48. 4K120 改实时写入管线：根源是 AVCaptureMovieFileOutput 把 >60fps 高帧率按慢动作重定时（120 拍成 30fps 慢放），帧率硬筛选/format/帧时长都对也改不了。现仅 4K120 档切 AVCaptureVideoDataOutput+AudioDataOutput+AVAssetWriter，样本原始 PTS 原样 append 写实时 120 轨道（不重定时），其余档位仍原生 MovieFileOutput 不动。120 输出与 movieOutput 互斥挂载不双挂抢带宽，模式/格式/换镜头/冷启动直进视频统一收敛，就绪守卫按实际录制输出判定；HDR 用 x420 10-bit+preservesDynamicHDRMetadata+HEVC Main10+Rec.2020/HLG+PreserveDynamicHDRMetadata（Dolby Vision 8.4 口径），SDR 用 420 8-bit+709/P3 色彩属性；编码期望帧率 120、约 90Mbps、背压丢帧保实时（丢帧记数不排队变慢动作）；音频 AAC 按麦克风真实采样率/声道，metadata 与 movie 路径同全量，保存链共用；中断自动收尾保已录部分。BootLog writer120 finished 记录 frames/dropped/duration/fps 供真机核对。已知风险：未压缩 4K120 数据输出+预览层带宽/发热高于原生直编，编码跟不上会丢帧（fps 以 BootLog 为准），杜比标识须真机相册确认。

续批三十（Fu 2026-12-28 优化建议一并改：重构护栏+油润直出，待冒烟+真机）：
49. 工程护栏：新增 .gitignore（__pycache__/构建产物/refs 参考素材本地留存不进仓库，CI 打包不拉 refs 加速）；新增 tools/check_luts.py LUT 单一真源校验（FilmStock cubeName 声明与 FilmCamera/LUTs/ 文件一一对应、孤儿/缺失报错、.cube 尺寸/行数/有限值合法），Codemagic 与 GitHub Actions 构建前各加一步先校验再编译；tools/__pycache__ 清理。
50. 巨型文件纯结构拆分（逻辑零改动）：ContentView 液态玻璃与通用 UI 组件抽 GlassComponents.swift（311 行），CameraManager 档位类型/CapturedPhoto/LocationTracker 抽 CameraTypes.swift（266 行），原文搬移；两新文件注册进 project.pbxproj（BuildFile/FileReference/Group/Sources），project.yml 目录源自动包含。ContentView 约 6397→6090 行、CameraManager 约 4522→4256 行，后续按取景/底栏/面板/相册与会话/视频/Live/深度继续拆。
51. 油润直出定版：点「油润」预设自动切 48MP（镜头支持时，不支持保持当前档并由实际档提示明示）、清后期曝光残留与胶片状态隔离；成片走 originalMode 零风格旁路（FilmProcessor 整段跳过 LUT/矩阵/曲线/颗粒/暗角/halation，只留光圈景深与斑马纹），无锐化靠成片后处理轻去锐化（采集恒 .quality 保多帧融合画质，降采集档绕开融合曾致画质差一截、Fu 已确认现画质可接受，不回退 speed/balanced）；存图 HEIF+gain map/0.98 高质量编码与 EXIF 全量不变，相册信息卡滤镜名改「油润直出」（原生改「原生」）不再笼统「原片」。已知边界：48MP HEIF 系统融合锐化无法在采集端关闭，去锐化为后处理压边缘峰；超广/前置无 48MP 时按镜头实际上限。

续批三十一（胶囊手势跟手修复，待冒烟+真机）：
52. 变焦/模式胶囊手势：普通 .gesture 改 .highPriorityGesture + DragGesture coordinateSpace .local，防外层抽屉/滑动手势抢走横拖；onEnded 按最终落点 v.location 兜底算档（极快划过/边缘抬起不再吸附错档，变焦补切倍率+轻震）；模式先收气泡（modeDragX/Index 置空动画）再 switchMode，视觉回弹与管线切换不打架；标签 lineLimit(1) 防裁断。switchMode 状态收口注释明示：setLiveMode(true) 内部 live 标记即清纯视频状态（纯视频判定 isVideoMode && !isLiveMode），不先 setVideoMode(false) 连拆连装两次重配；liquidGlass 修饰符内无自带手势（已核 GlassComponents），不与外层打架。

续批三十二（GPT 液态审查修复，待冒烟+真机）：
53. flashTopButton 复核完整无串段（GPT 所见为节选拼接假象，快门 label/括号齐全）；模式胶囊录制/合成锁定态明示（胶囊淡化、玻璃非交互、松手落别档分别 toast「录制中…/合成中…」，switchMode 守卫同口径）；变焦/模式气泡拖动跟手关隐式动画（Transaction disablesAnimations，展开/收缩仍弹簧），模式 thumb 加高光描边、拖动时更通透；顶栏菜单切换不再 .id 整卡销毁重建，同外壳 contentTransition 淡换+尺寸弹簧形变连贯；胶片抽屉下滑关闭只绑抓手+顶栏区，抽屉内滚动不再误触发；Live 震动去重（删 sensoryFeedback 双路，真机已确认 generator 路生效，按下单震+合成完成 doubleLight）。

续批三十三（GPT 玻璃封装审查微调，待冒烟+真机）：
54. 玻璃通透度微调：LiquidGlassSurface 大玻璃面黑衬底 0.38→0.10（注释与实现对齐，折射透出取景、不再暗色磨砂卡，亮景白字可读性待真机确认）；拖动气泡色散描边降噪（青 0.55→0.28、品红 0.35→0.18、黄 0.45→0.24，白高光环 0.35→0.22，外阴影 0.3→0.2，放大不再彩虹圈）；旧系统降级染色玻璃 tint 0.72→0.40（ultraThinMaterial 上不再实心色块，选中态仍可辨）。

## 1.0.1（2026-12-27 打磨批，本批 18 项）

1. 点选按钮过渡动画补齐：统一弹簧过渡 + 按压轻缩回弹，选中态/菜单/预设/风格/相机/页签平滑切换，不碰滑杆与下滑横滑手势。
2. App 图标图形缩小约 14%（1024 浅/深两张，背景与风格不变），留白更协调。
3. 编辑页整体收缩协调：图片下移，取消/保存/风格标题下移不压状态栏，滤镜框收缩，底部导航缩小，图片仍大。
4. 拍照顶栏 HDR 图标紧跟闪光灯后边。
5. 删除富士 Provia（富士留 CC/CN/NN，Provia LUT 文件删除、旧收藏 ID 自动失效回退）。
6. 编辑风格大标题改模拟机型名，类型名在方框下。
7. 光圈深度虚化改进：portrait/hair/glasses matte 喂给 CIDepthBlurEffect 工厂内部做边缘分离（旧版传 nil 只剩低分辨率 disparity，再把 matte 大羽化贴回主体糊发丝出光晕，现取消贴回）；深度模式采集 hair/glasses 语义抠图（output 超集 opt-in、settings 子集、回调同方向变换，保存/编辑全链路传递）；无深度回退 mask 微腐蚀+小羽化贴轮廓、峰值提高、成片分割 accurate+1280、预览 mask 250ms 复用防抖防卡；深度回退双侧散景（近景也虚）+smoothstep 焦点平台。
8. 胶片下 HDR 不再减弱：根源胶片基底压暗高光后原样贴 gain map 使重建峰值同步降低，现逐像素补偿 gain（g′=min(1,r×g)，r 为原/胶片基底亮度比封顶 1.5，曝光 EV 扣除），基底与 gain 原点对齐、回填原始 properties/headroom，编辑保存经登记配对改走 HEIF、水印画进基底带 gain 编码、元数据/Live 标识合并一次重编码保 gain。
9. 原生/油润预设下不出现原片按钮。
10. 胶片预设下也不出现原片开关。
11. 样片三预设对应全：原生=原始对原生效果、油润=原始对无锐化油润、胶片=原始对当前相机当前风格且全部风格可达，整页上原始下效果等高居中、留空均衡，页内可切预设预览。
12. 色彩力度再加：strengthen 1.15→1.30、13 款重烘、默认强度 90-96%，满格封顶 0.65 不变，App 管线两两 ΔE 中位默认 8.47/11.41、满格 9.09/12.35，满格平均饱和最高 0.632 不过艳。
13. iPhone 5s 古早暖黄减弱：白平衡/分离色调暖减半、绿黄偏移回收，改名古早微暖。
14. 华为 P9 徕卡德味加强：标准档系数 0.60→0.84、红扎实深沉、绿沉、蓝青冷、影蓝紫高光橙黄分离色调加大、暗部更深高光滚降，标准/鲜艳 ΔE 拉开。
15. 胶片预设锐化默认关、油润出图：切到胶片强制回关，可手动开。
16. 设置外观跟随系统/浅色/深色，持久化全 App 生效（设置/版本页浅色适配，取景编辑照片面保持深色）。
17. 曝光条对焦时出现、自动收起恢复；调整后双击曝光条调节按钮恢复默认 0。
18. 格式菜单脚注跟随实际预设/风格（选原生显示原生）。

另：光圈按钮 ƒ 图标居中（斜体字形顶部右倾超出排版框，显式居中 + 光学左移 1pt 对齐圆心）。

续批（同 1.0.1，Fu 2026-12-27 11:29-11:46 反馈，待冒烟+真机）：

19. 编辑页图片再下移约 2mm、图框上下各收 6pt，取消/保存相对图框上错 6pt 错开协调；底部导航圆角改栏高一半（999 超高胶囊液态玻璃两端裁切是两边不完整的根源）+ 内边距加大，两边完整。
20. 浅色全 App 生效：根源是 preferredColorScheme 只改系统控件，写死黑底白字不跟随；新增动态色（背景/面板/主文字/填充按 trait 解析）替换拍摄/相册/编辑/样片/菜单 chrome，取景与照片面保持深色看图。
21. 对焦后曝光条整体缩小（长 150→112、宽 44→36、图标/内边距同缩），双击恢复默认与 3.5 秒自动收起不变。
22. 点按对焦灵敏：根源一次 .autoFocus 锁死、无连续恢复、坐标不扣 aspect-fill 裁切/前置镜像、模式不查支持硬设。现对焦框立即出现，坐标换算到成片，单次对焦/测光后 4 秒同点恢复连续，场景大变（subjectAreaDidChange）恢复中心连续，默认连续对焦/测光+监控开启。
23. 光圈虚化再修：深度/matte/gain map 原点归一对齐（裁切 origin 错位是光晕来源之一）、inputFocusRect 跟点按对焦点、HDR gain map 喂虚化滤镜、回退焦点 disparity 改 matte/对焦点区域实测中位数（旧写死 0.55）、焦点平台随光圈收窄、半径/峰值档位渐进封顶。第三方仍拿不到苹果人像管线，属接近而非等同。
24. Live 开防抖图标：顶栏按钮收窄保证一排完整、去掉 scale transition、图标显示实际生效档（封顶/降级如实显示），Live 关隐藏不留空；同档点选也重新应用刷新实际档。
25. 画质修复（重点）：采集恒 .quality 最高多帧融合（旧无锐化 balanced、HDR 关 speed 绕开 Deep Fusion 是画质差根源），油润改后处理轻去锐化、原生不再叠 unsharp、胶片锐化补量 0.65→0.32；原生无修改（无裁切/水印/光圈/镜像）直通系统原文件不重编码，P3/HDR gain map/EXIF/Live 配对原样，GPS 已有不重写；胶片/编辑/元数据编码质量 0.92/0.95→0.98；导出 HEIF/JPEG 任何方向直通、元数据完整时零重编码、Live 标识复用不转码、方向元数据原样保留不强制=1。胶片管线不切 P3：LUT 按 sRGB 烘焙，P3 采样会移色；原生直通已保 P3。长按 32 帧合成不在本批。

续批二（同 1.0.1，Fu 2026-12-27 19:47-20:17 反馈，待冒烟+真机）：

26. 新手引导卡垂直居中（旧太靠上）。
27. APP 相册删除/导入：大图单删、多选+全选批量删（确认框，Live .MOV/RAW .DNG 配对一并删不留孤儿）；PhotosPicker 导入系统照片（最多 20 张）原数据落盘保 EXIF/HDR/P3，PNG 转 HEIF，导入后点图编辑加滤镜。
28. 编辑页图片真居中下移：根源图框满高、4:3 图上下黑边吃掉下移量；现顶栏独立行，图框按底图宽高比拟合剩余区居中，取消/保存与图片错开，底部导航完整。
29. 色彩细节优化（不改性格/强度、不重烘 LUT）：黑位锚定曲线收敛（0.15→0.135、0.85→0.865，暗部不压死高光不冲），加轻 CIVibrance 0.10 只补低饱和区护肤色。
30. 光圈虚化重做（人物+非人物同一套，Fu 红包样张：同平面红包被虚只剩手清）：弃 CIDepthBlurEffect 黑盒主导，改深度图+对焦点焦平面为主、portrait/hair/glasses matte 为辅；焦点 disparity 对焦点区域实测中位数+IQR 可靠度，焦平面容差放宽 ±38%→22% 同平面全清；matte/mask 经 CIGuidedFilter 以原图引导细化贴发丝/轮廓消硬边光晕，主体区压低虚化；深度不可靠自动减弱不乱虚；无深度回退人像分割加覆盖率门控+引导细化+峰值收敛，预览虚化减弱。BootLog 记录 matte 尺寸/覆盖率、焦点 disparity、可靠度。第三方仍非苹果人像管线。
31. Live 防抖真生效：根源 reconcile 在 begin/commit 事务内设连接防抖、commit 后系统重置档位且无人重申；现 fast-path 与搜索路径 commit 后均 applyStabilization 重申，图标显示实际档。
32. 编辑参数页整页可滑：根源自绘 GuardedSlider DragGesture(minimumDistance:2) 吃掉竖滑，右侧滑杆区滑不动；改原生 Slider（UIKit 方向判定，竖滑让 ScrollView、横滑调值），全 App 滑杆同步，误触减少。
33. 油润 2.0 已砍掉（Fu 2026-12-27 决定：多帧合成太慢、成片黑）：开关/UI/互斥/多帧采集与融合/进度/样片示意全部移除，普通油润恢复原行为，Live/闪光/RAW/像素/光圈/防抖不再受其影响。本批其余修复保留。

续批三（同 1.0.1，Fu 2026-12-27 21:19 反馈，待冒烟+真机）：

34. 理光 GR 正片发灰过曝修复：源拟合 LUT 中间调异常抬升（0.5→0.70）且 0.5-0.69 非单调回落；按输入亮度增益校正重烘 RicohGRPositive.cube，中性轴 0.5→0.53 单调、高光滚降恢复、饱和微补，不再 strengthen 放大。负片不变。
35. APP 相册大图长按播放 Live（配对 .MOV 按住播、松开停回静图，LIVE 角标）；网格长按滑动拖选（系统相册式整段选/取消、近边缘自动滚动、震动），与大图长按不冲突，删除/导出照常。
36. Live 防抖防抖优先策略：Live 开且防抖非关时只选支持 cinematicExtended/Enhanced 的 format，像素/质量档可降、防抖不降，预览连接防抖关释放管线，先设 preferred 再开 Live，commit 后核 active 真生效才算数；穷尽仍无解则隐藏照片 Live 防抖图标并如实提示（视频防抖保留），actual 恒由 active 反查不假装。
37. 编辑页图片捏合缩放+拖动平移看颗粒（双击放大/复位，放大时预览升采样 2600 渲染细节真实）。
38. 流畅度：页面/面板/菜单统一弹簧过渡（相册/编辑/设置/样片/版本入场淡入上浮，顶栏菜单交叉过渡，不再硬切）；预览重复帧跳过、单锁快照、Equatable 跳过无谓重渲染、水平仪/直方图发布节流。
39. 编辑页 RAW 方向修复：RAW 解码宽高与成片不一致时以成片为准补转 90°，方向已对不双转。
40. 滤镜强度滑条重映射：默认约 2/3 处（各风格 64-68%）即旧版 90 多效果（实际混合 0.586-0.617 与旧默认基本一致，默认效果不抬），右侧留加力，满格实际封顶 0.75 平缓不过艳；拍摄/编辑/样片/对比图同一映射。

续批四（同 1.0.1，Fu 2026-12-27 21:58 定版，待冒烟+真机）：

41. 三模式视频/照片/Live：人像档换 Live 相机，光圈留照片档选项；照片防抖不开图标隐藏，视频预览原色不着色无滤镜行。
42. Live 相机：视频管线防抖恒生效（实际档 active 反查），默认 4K30 SDR，滤镜逐帧烘入片段、静图走直存管线同滤镜；点按照片、长按环形缓冲前后各 1.5 秒合成 Live 配对（同基名入 APP 相册，导出写配对标识），音频有权限才带，合成失败静图照常保存。顶栏只留防抖/格式/设置，橙圈快门，滤镜列表与照片共用。
43. 视频 4K 120：格式菜单第一行 1080P 30/60、第二行 4K 30/60/120 等宽；120 防抖默认关闭且菜单变灰，切回 30/60 恢复偏好档；Live 最高 4K60。
44. 编辑自定义调色盘返回修复：左上改「返回」、右上关闭钮、下滑收起、切页签自动退出调色盘，顶栏层级高于预览不被遮。
45. 大图页删除移右上角（信息/张数旁），底部保存与编辑左右拉开。
46. 流畅度深挖（不砍功能）：弹簧响应缩短（点选 0.26/面板 0.34/整页 0.38）、预览宽 960→854（视频直通 720、菜单打开 640 关后立即恢复）、CIColorCube 滤镜按 LUT id 缓存模板 copy 使用、相册缩略图降采样 420→360。所有缓存/跳帧/Equatable 逐项保证参数变化立即生效：预览 Equatable 含 stock/adj/cube id/HDR/降载标志，coordinator apply 逐项比对 bump 版本，LUT 缓存按 id 键换滤镜即换模板，Live 滤镜每次变化同步。
47. HDR 核查：原生直通原文件保 gain map；油润/胶片 gain map 逐像素补偿+原始 properties 回填保 headroom，HDR 关时直存不再写 gain map（开关真生效）；预览 EDR 层保留（rgba16Float 不降级），照片/Live 预览轻曝光点亮贴近视频界面，不改胶片 sRGB 色彩空间、不为 HDR 牺牲色彩，与原生差距可接受（Fu 定调）。Live 相机 SDR 合成无 HDR gain map。

续批五（同 1.0.1，Fu 2026-12-27 23:03 修复批，待冒烟+真机）：

48. 原生 HDR 点亮对齐视频：相册大图 UIImageReader 保 gain map 解码+allowedDynamicRange(.high)；预览高光掩膜增亮进 EDR（原生贴近视频、胶片轻抬不洗色），HLG 预览帧 10-bit 不再 8-bit 截断；FilmProcessor edrImage gain map 合成 helper。
49. 胶片面板相机与滤镜双向滚动同步（六点面板+样片页，选中即滚到对应项，不成环）。
50. 相册删除/导入/编辑保存后主界面缩略图立即刷新，删空清占位。
51. 光圈整条砍掉：UI/深度采集/抠图/虚化管线全删，位置换曝光补偿（竖滑杆、双击归零、数值标签、设备限幅）。
52. 相册 Live 播完自动停、播放层不吃手势，下滑/分页恢复；删除确认移根层完整显示不被遮挡，弹窗层级审计。
53. Live 配对与信息：合成 Live 静图/片段同一 content identifier，导出逐项比对不一致重写视频保原 metadata；静图全量 EXIF（相机/镜头/ISO/焦距/光圈/快门/GPS/滤镜），资产时间用拍摄时刻。
54. 4K 120 闪退与编码：根源 ProRes format 被选中与 HEVC settings 不一致；全档排除 ProRes/Log、帧率区间真校验、movie 恒 HEVC Main10 杜比视界、录制前全校验不合格 toast 不硬录；视频 metadata 全量（机型/镜头/ISO/位置/时间）。
55. 拍摄信息统一：照片/Live/视频同一信息卡版式与徽标，PhotoSaver.ShootingInfo helper。
56. 流畅度再深挖（不砍功能、参数立即生效）：编辑渲染去固定防抖同帧启动+单飞补帧、子视图 Equatable 隔离重算、水平仪/直方图独占订阅、相册解码去重预取零主线程文件查询、玻璃嵌套与大模糊降成本、预览 60fps 封顶与环形编码门控、LUT 缓存内容指纹、保存异步。

续批六（同 1.0.1，Fu 2026-12-27 23:40 定版，待冒烟+真机）：

57. 视频无法录制+切视频闪退修复：根源会话预设 .high（上限 1080p）与 4K 手动 format 冲突、SDR 候选硬要求 sRGB、录制校验 dims/帧率区间/HEVC 三重过严。改视频 .inputPriority、候选尺寸帧率降档兜底（精确>覆盖>最接近较小）、色彩空间只切 format 支持者（sRGB>P3>其它）、编码 HEVC>H.264>默认不整档拒绝、校验只拦 ProRes/无连接，录制前逐档降档重配并明示实际档。4K120 恒 HEVC Main10 杜比视界（支持时）。
58. 照片档去 Live 图标且不拍 Live，闪光灯移到原 Live 位置（HDR 之后）；Live 只在 Live 档。
59. 曝光按钮只要图标不要字；曝光面板竖竖横：左竖杆 EV、右竖杆 ISO（对数）、下横杆快门短杆居中（对数），任一手动 custom 曝光锁定 ISO+快门（另一项定格），双击恢复全自动；数值钳进 format 区间，换镜头/format/模式后钳制恢复，点按对焦不抢手动 AE。
60. Live 防抖图标放设置与帧率之间，独立档位默认关闭、手动开启（持久化首次默认关），与视频防抖互不影响。
61. Live 长按系统级轻震：开始一下，合成结束弹跳两下。

续批七（同 1.0.1，Fu 2026-12-28 00:22 定版，待冒烟+真机）：

62. 视频仍 ProRes+4K 闪退根治：根源编码设置在 begin/commit 事务内下发被连接重建冲掉回落默认 ProRes，且手动 Main10 profile 与 4K120 组合不匹配抛异常。改 commit 后下发（进视频/切档/configure/录制前四处）、只下发 codec 不手动 profile（HLG 下系统自选 Main10/DV）、下发后读回 outputSettings 校验并 BootLog 记录 target/readback/available/subtype；录制前校验读回必须 HEVC/H264，读回 ProRes/空走逐档降档重配并 toast 明示，绝不硬录。视频管线停用拍照连接释放带宽。
63. 曝光面板整体上提（底距 14→68），下横杆快门避开倍数胶囊完整显示，竖竖横布局不变。
64. Live 震动修复：常驻 feedback generator+按下预热+intensity 1.0（临时 generator 不 prepare 轻震没感觉是根源）；开始一下，结束双弹跳按 Live 时长定时触发，不依赖合成成功/松手手势（合成中快门 disabled 手势会被取消）。
65. 流畅度继续：视频模式预览帧回调封顶 30fps（4K120 不再逐帧建 CIImage 处理，录制不受影响，参数下一接受帧生效）、HLG 色彩空间缓存不逐帧创建；不砍功能。

续批八（同 1.0.1，Fu 2026-12-28 00:38 定版，待冒烟+真机）：

66. 视频套用原生管线（Fu 定版）：预览 AVCaptureVideoPreviewLayer 直连会话、MovieFileOutput 系统默认编码，不套帧处理不手动下发编码；录制前校验（isActive+读回+降档重配）全删，只拦会话未运行/movie 输出不在会话，全档全镜头可录。
67. Live 偶发闪退+无震动：环形帧长边封顶 1280（旧竖帧 1920x3413）、编码门控 24fps、合成逐帧 autoreleasepool 降内存；震动恒主线程触发+常驻 generator 预热，开始一下结束双弹跳，设置默认开。
68. 曝光面板缩小：竖杆 150→104、下横杆 190→150、内边距收紧，竖竖横不变不重叠倍数。
69. 视频预览帧率匹配档位：原生预览层帧率由 device 帧时长决定与录制一致；照片/Live 回调节流 60fps。
70. 视频不要防抖（Fu 定版）：格式菜单保留，只删防抖段/偏好/连接应用，纯视频三连接恒 off、不因防抖能力偏选 format；Live 防抖保留默认关手动开。视频不套滤镜（原生预览层+六点钮隐藏+抽屉禁用）。
续批九（同 1.0.1，Fu 2026-12-28 01:29 反馈，待冒烟+真机）：
71. ProRes 根源：capture format 的 media subtype 是像素格式不是编码，旧排除永不命中，422 10-bit ProRes format 被选中。现只选 420 8/10-bit format，录制前按 Apple 文档在连接上显式下发 HEVC codec 并记日志。
72. 4K60 闪退：纯视频卸下 photo/videoData 输出，只留 movie+原生预览层（AVCam 管线），回照片/Live 恢复。
73. Live 偶发闪退：音频 writer 参数取源样本真实采样率/声道（写死 44.1k 不匹配 append 抛异常），片段 pts 严格递增。
74. Live 震动加强：长按触发点确认在快门手势 0.4 秒任务内，开始/结束双弹跳改 medium 系统震动。

续批十（同 1.0.1，Fu 2026-12-28 01:50 反馈，待冒烟+真机）：
75. 视频 HDR/杜比视界：format 统一评分（帧率包含>尺寸精确>HDR），HDR 能力认 HLG 色彩空间或 isVideoHDRSupported 任一，420 白名单放宽、422 仍排除；录制设置按 Apple Dolby Vision 文档下发 HEVC Main10+Rec.2020/HLG 色彩属性+HDR 元数据自动插入（逐键查 supportedOutputSettingsKeys），不再只下发 codec 编成 8-bit SDR。
76. 4K120 不再慢动作：旧评分尺寸权重压过帧率选到 4K30 format，现帧率区间真包含为第一优先级；帧时长精确 timescale 1/120，压缩设置带期望源帧率。
77. 元数据对齐原生：机型写营销名（iPhone 16 Pro）不再写 iPhone17,1，视频加 QuickTime 原生键 make/model/software/camera.lens_model/focal_length.35mm_equivalent，相册显示主相机/等效焦距；静图 EXIF Model 同步。
78. Live 偶发闪退深挖：合成期间暂停环形编码（共享 CIContext 并发渲染嫌疑）、静图物化拷贝防像素缓冲回收、音频 timing 条目数按源样本+pts 严格递增+等 writer 就绪再 append、writer 失败即停 append。
79. Live 震动改策略（Fu 定版）：touch down 即震（ButtonStyle isPressed 上报，不依赖 DragGesture 与 Button 手势竞争），长按触发合成后定时双震收尾。
80. AI 构图仅研究记录（docs/ai-composition-research.md），未加功能。

## 1.0.0（初版，此前全部修改合并去重）

原 1.0.1 大批次、1.0.2 全批优化、1.0.3 界面收尾及各续批的修改内容重复合并如下，只记最终形态。

### 模拟相机与色彩
- 模拟相机：诺基亚 808「浓郁/自然」、哈苏 X2D「HNCS/人像」、iPhone 5s「古早/清透」、理光 GR 正负片、富士 Provia/CC/CN/NN、华为 P9 徕卡「标准/鲜艳」，照成品图分析烘焙 33 格 .cube LUT 进包（LUTs 文件夹注册进 Resources）；去佳能、去 Velvia。
- 每款相机有自己的色彩性格：色相方向、选择性饱和、曲线形状、分离色调拉开差异——808 绿往青墨绿深蔚、哈苏亮净低饱和、5s 暖旧含光晕噪点层、理光正片红蓝扎实/负片褪色朱红、富士四经典照原厂差异、P9 中性微冷红扎实绿深沉；第二风格是独立性格轴，不是第一风格的缩放版。
- 色彩管线统一显式 sRGB（烘焙/CubeLUT/CIContext/预览 drawable/导出同一声明，成片解码保留内嵌色彩配置由系统转换），对比图按 App 真实管线出，相机里与对比图一致、差异不再被洗掉。
- 模拟强度默认克制偏高、满格封顶在好看上限（实际混合上限 0.65），拉满也不过艳发红；取景黑位压实不雾蒙蒙，halation 只进真高光。
- 导入 .cube LUT（文件选择、列表可选可删，存 Documents/LUTs）；收藏风格长按星标置顶（星标不常显），风格条/相机条/三级色彩配置共享状态源即时同步、收藏后自动滚到最前。
- 样片固定打包图整页对比：上原始、下当前滤镜，图片完整显示放不满居中，横滑切相机跟随；风格缩略图固定样片逐款默认强度渲染并预缓存，打开菜单即显示。

### 拍摄
- 原生取景不套处理（原片/视频直通）；一键预设「原生 / 油润 / 胶片」三等宽；原片模式独立开关，开启后菜单瘦身只留必要项。
- HDR 默认开且真生效：Smart HDR 成片提取 gain map、保存走 Adaptive HDR HEIF 写回（iOS 18+，失败回退 JPEG），写 EXIF/Live 标识重编码保留 gain map；视频 HLG/Dolby Vision 优先（不支持降级提示），预览 EDR 显示高亮。
- 锐化开关真有效：开=quality 多帧原生亮堂，关=speed 绕开 Deep Fusion 油润出图，按钮文字标明「锐化开/无锐化」。
- Live 真生效：按 Apple AVCam 拍照管线重配（.photo 预设、原生拍照型 format 优先、commit 后探针、最终配置实测自动降档并提示实际档位、音频输入），导出写配对 content identifier + still-image-time，Live 咔嚓声不录入（环境声照常）。
- 防抖分级真生效并提示实际档位：照片防抖 Live 开才生效、关则关闭，防抖图标紧跟 Live 后边、Live 关隐藏不留空平滑补位；视频防抖收进视频格式菜单，整体减弱、三级差距拉开（standard/cinematic/cinematicExtended，4K60 封顶二级）。
- 光圈模拟景深：拍摄时系统深度采集（LiDAR/双摄/TrueDepth）+ 人像抠图，CIDepthBlurEffect 虚化，调节一键恢复默认 ƒ/8；光圈/曝光/强度/颗粒全套液态阻尼滑杆（拖动拉长形变、阻尼跟随、松手弹簧落定、防误触）。
- 12/24/48MP 与普通/RAW 格式菜单（RAW 双存、编辑不覆盖 RAW）；照片命名与系统一致 IMG_XXXX，APP 相册与导出同名。
- 地理位置权限 + EXIF GPS 写入 + 设置开关；相机/镜头/ISO/焦距/EV/光圈/快门写回成片 EXIF，系统相册信息完整。
- 前置多画幅 + 竖握横构图模拟（iPhone 17 式裁切），双箭头扩/收视野（广角全幅约 12MP/裁切收窄约 7MP）+ 旋转取景框图标，画幅前置 4:3 不带「横」字；照片方向彻底修复（竖/横拍、前置镜像、RAW 解码、保存元数据方向=1 防双转）。
- 视频原始录制不套滤镜颗粒，格式 1080P 30/60、4K 30/60，4K60 真生效；取景只套色彩（颗粒/暗角/光晕拍后加）、预览 60 帧降采样，少发热不卡顿跟手。
- 按住取景看原图松手恢复；定时拍摄；水印/时间戳样式/位置可选、时间戳文字可自定义、预览可见，只在设置里出现且默认关闭；颗粒调节只在质感「颗粒」按钮点亮时出现、只留一个。

### 界面与交互
- 液态玻璃真用 iOS 26 交互式 glassEffect（点选形变高光，低版本磨玻璃兜底），不用 GlassEffectContainer 防胶囊变形；快门完整外圈、倍数/模式胶囊固定不变形。
- 菜单隐藏呼出、互不重叠，层级越深底层越淡，任何菜单下滑返回上一级或隐藏；二级菜单单层简化不套胶囊。
- 取景框顶部按钮都有二级菜单（防抖/闪光/Live/画幅/格式像素/HDR/常亮灯/视频格式），点开顶栏下方液态玻璃选择卡，一次只开一个，再点同一按钮或菜单外收起、点其他顶栏按钮直接切换；设置齿轮进设置页。
- 六点菜单：胶片·质感合并一页、模拟相机栏移到最上、菜单精简去重复项、六点图标横向两行三列、页面按内容收紧无空缺、二级悬停上拉三级详情（介绍/色彩/画质/画幅）。
- 胶片选择不重复相机名；原片横向、样片靠右，面板选中收橙改白；界面统一落日橙黄同图标；新手引导上移不与倍数重叠、水平线弱化。
- 编辑页：图片占大头、取消/保存固定好点不被刘海遮挡、风格/质感/调整三面板统一高度内部滚动不遮图、自定义调色盘正方形缩小居中、滑杆做小防误触、恢复默认不错位、画幅居中对齐。
- 版本更新页每版可折叠展开；设置作者 Fu × Muse + 简单介绍，不加 LUT 鸣谢。

### 相册与权限
- APP 内置相册：拍摄先存 APP 内，查看页点保存才导出系统相册，保存目的地自选；编辑导出尺寸与原图一致（439MP 尺寸 bug 已修）。
- 大图左右滑动看图（原生横向分页）、放大拖动平移、空白处下拉返回拍摄；上滑信息卡：滤镜名置顶 + 文件/尺寸/时间/ISO焦距EV光圈快门/设备/位置，保存时滤镜名写 EXIF 随文件走，开着卡左右滑跟随刷新快速对比，顶栏 ⓘ 也可开。
- 批量多选导出系统相册（含 Live/RAW 配对）；原片照片进编辑选滤镜/调强度即套用；缩略图/大图内存缓存，滚动不卡。
- 权限开关与系统授权同步：设置「权限」卡相册/地理位置，未授权打开弹系统授权、已拒绝提示去系统设置，从系统设置回来自动刷新状态。

---
注：本文件为内部详细记录（原 VERSION.md 全文，含代码级修复账）。App 内与 VERSION.md 只放用户向精简亮点。

## 续批三十四（2026-12-28 真机反馈 11 项）
1. 原生/油润控制面板按内容高度收小（fixedSize 纵向），胶片面板保留 ScrollView maxHeight 640，高度动画。
2. 相册详情信息按钮/关闭/返回/删除热区扩至 44 全圆 contentShape，信息卡下滑手势不再抢 X 单点。
3. 胶片缩略图首开：precache key 含 refreshToken、onAppear 同步读缓存、生成重试 4 轮、预热时机增加；编辑页图片首显 onAppear 触发渲染。
4. 对焦框/小太阳落日橙，1pt 细线连接框与太阳。
5. 相册按钮单点：热区与手势优先级修复（保存/信息/删除/返回）。
6. 油润选择时曝光微降 -0.3（仅当前 EV≈0 时，尊重手动 EV，离开恢复）。
7. 4K120 writer 防御：各阶段 BootLog、无效 PTS/尺寸/writer 状态守卫、失败走 toast 不闪退。
8. 切镜头像素档重下发 maxPhotoDimensions，12MP 卡死修复。
9. 原生直通记录「原生」不再 nil/旧照片；Live filterName 原生/油润直出按锐化区分；锐化开关走 applyPreset 同步状态。
10. 镜头名中文：EXIF LensModel 写「主摄像头 24mm f/1.78」式，超广/长焦对应中文。
11. 拖动气泡果冻椭圆：横向拉伸至约 1.34、纵向压至 0.85，速度相关，松手弹回圆。
- 油润 EV 只保留 CameraManager 一处 -0.3（避免与界面层叠成 -0.6）；去锐化模糊混合 0.38→0.24 收油腻。

## 续批三十五（2026-12-28 油润干净向）
- 油润（originalMode 且锐化关）改「数毛不锐化」：FilmProcessor.applyOilyClean——影调曲线黑位锚定 0/暗部 0.25→0.245/中间调不动/高光肩部 0.75→0.73、1→0.97 平缓滚降；饱和 0.96 微收、对比 1.02，不移色相、无光晕无抬黑（油润路径本就无 halation/LUT）。
- 微反差：大半径（长边 0.8%，下限 6px）CIUnsharpMask 量 0.10，局部对比立纹理、无边缘白边；去锐化模糊混合 0.24→0.14、半径 0.0009→0.0007 长边，只压系统锐化峰。
- 预览同步影调/色彩步（此前预览原片直通），微反差/去锐化只在成片；原生（锐化开）路径不变。曝光 -0.3EV 仍只 CameraManager 一处。
- 保留「油润」名与预设，不新增档位；App 内/VERSION 油润亮点文案同步为干净通透向。

## 续批三十六（2026-12-28 滤镜优化）
- check_luts.py 质量护栏：硬失败=数值越界[0,1]/DOMAIN 非 0..1/1D 混排/灰阶亮度倒退>0.002/灰阶单步>0.10（断层）/邻格跳变>0.50（撕裂）；警告不阻断=邻格跳变>0.18、灰阶色偏>0.12、高光裁切>10%、灰阶单步>0.06、网格<33。现 13 款全 33³ 通过，警告 14 条（808 鲜艳邻格 0.432、富士 CN 0.362、P9 鲜艳 0.345、哈苏 HNCS 裁切 17.4%、富士 NN 灰阶色偏 0.202 等，属性格不强改）。Codemagic/GitHub CI 已挂此脚本。
- 色彩守护核 lumenFilterGuard（强度混合后、预览成片共用，量随 effectiveStrength，强度 0 恒等，默认 UI 0.66/实际约 0.60 保持不变）：高光肩部 0.80 以上压缩（默认 1→0.988）；肤色/美食暖色（r>g>b、中高亮度）过饱和轻收（≤0.14×amount）；暗部去饱和（≤0.16×amount，越暗越收）。核不可用回退纯肩部 CIToneCurve。
- 中间调微反差：大半径（长边 0.6%，下限 3px）CIUnsharpMask 量 0.08×effectiveStrength（默认约 0.05），预览/成片共用、半径按 extent 比例对齐，非边缘锐化。
- 颗粒改亮度加权核 lumenGrain：中间调权重峰值、暗部/高光约 1/4，单色只动亮度；旧恒定 alpha overlay 仅作核不可用回退。量 grainAmount×0.22 与旧观感接近。
- 预览/成片对齐审计：色彩步（LUT/矩阵/曲线/黑位锚定/vibrance/强度混合/守护/微反差）预览成片同源同 adj 快照；预览仍跳过 halation/漏光/暗角/质感/柔化/颗粒（重活与发雾项，刻意）；编辑预览与保存、Live 帧、缩略图均走全量 process。视频 rawPreview 原生层直通、彻底旁路滤镜（不空跑 0 强度），4K120 不受影响。
- 未动：.cube 色彩本身、默认强度、油润/原生路径。

## 续批三十七（2026-12-28 4K120 点录制闪退根治）
- 根因（真机崩溃日志）：EXC_CRASH/SIGABRT，film.camera.session 队列 startRecording(withAudio:) 内 commitConfiguration 触发 _validateAudioConfiguration 未捕获 NSException；内存约 306MB 非 Jetsam。旧版录制瞬间分两次提交：先单独挂麦克风输入（120 档 movieOutput 已卸、无音频输出的中间态），再挂 writerAudioOutput；且 Live 残留 audioOutput 可与 writerAudioOutput 双挂。
- 修法：新增 ensureRecordingAudioInput(reason:)，在 configure/setPipelineMode/setVideoFormat/replaceInput 既有事务内把麦克风输入与音频输出（120=writerAudioOutput，非 120=movieOutput 收音并卸 writer 音频输出）一次挂齐，canAddInput/canAddOutput 全守卫，输出挂不上撤输入保提交合法；未授权不挂。ensureLiveAudioInput 同步互斥（先卸 writerAudioOutput、输出挂不上撤输入）。退视频一并卸 audioOutput/writerAudioOutput。
- startRecording 永不改会话配置（零 begin/commit）：只核对 audioInput 在会话内 + 音频输出/连接就绪，未就绪降级无声录制 + toast「录制中（音频未就绪，无声）」+ BootLog fallback；movie 无声时关音频连接防残留输入偷录。首次麦克风授权回来走 prepareRecordingAudio 独立事务（FIFO 在 startRecording 前），不在录制入口内配。

## 续批三十八（2026-12-28 抽屉误触 + 相册拖选）
- 胶片抽屉误触：删取景 simultaneous DragGesture 上滑呼出（height<-60 任意上滑即开，调曝光/握持易蹭）；抽屉唯一入口改六点面板顶栏「风格」按钮（视频模式不显示，与六点钮同规则），openFilmDrawer 本就关面板/顶栏菜单。引导文案同步。
- 相册拖选不生效根因：LongPress sequenced Drag 挂 ScrollView .gesture 被滚动手势吞；且 albumScroll/albumGrid 两个 coordinateSpace 叠同一 ScrollView 互相覆盖。
- 修法：albumGrid 坐标系移到 LazyVGrid（内容坐标，格子 frame 与落点同系不随滚动漂），拖选手势 simultaneous 挂网格手工状态机——普通模式长按 0.35s（移动>24pt 判滚动放弃本次触摸）定锚拖选，多选模式移动>12pt 直接滑动连选；拖选中 scrollDisabled 锁滚动、近边缘自动滚动保留；松手 suppressTapUntil 0.35s 防同触摸 tap 把锚点切回；下拉返回手势加 !dragSelecting 守卫。

## 续批三十九（2026-12-28 拆包：13 文件，纯结构迁移）
- Fu 批准先拆包再修下一批（4K120 砍档/缩略图首开/浅色模式/引导确认键均未动，留下一批）。只搬代码不改逻辑：逐行比对旧 9 文件 vs 新 13 文件，除文件头注释与 TextureRefiner 的 extension 包裹外零代码增删。
- 映射：CameraTypes=原 CameraTypes+FilmStock；GlassComponents=原 GlassComponents+ContentView 通用 UI（水印控件/滑杆/水平仪直方图叠层/质感控件/风格条/样片/调色盘/编辑 TabBar）；CameraControl=CameraManager 主类+实时帧/拍照回调；VideoRecorder=原视频 extension+文件录制回调；LiveCapture=原 Live extension；FilmFilterEngine=FilmProcessor 主体+CubeLUT/CIImage；TextureRefiner=applyTexture/applySoftnessClarity/applyFilterGuard/applyOilyClean/blend 以 extension 迁出（静态核留引擎）；PhotoSaver=保存/元数据/DepthSidecar+嵌套 AppAlbum 入口；AlbumManager=AppAlbumCore/AppAlbum+相册/大图/信息卡 UI（自 EditView）；EditView=编辑页本体；CameraView=ContentView 主取景+预览层（struct 名 ContentView 不变）；AppState=状态/枚举/缓存/设置页（自 ContentView）；FilmCameraApp 不变。
- 访问级机械调整（非逻辑）：跨文件 extension 需访问的 CameraManager/FilmProcessor/AppState 成员 private→internal，AppAlbumCore private→internal；同文件私有的 @State/相册 private 结构/保存核 private 保持不变。
- project.pbxproj 登记 13 文件（删 ContentView/CameraManager/FilmStock/FilmProcessor 旧名）；project.yml 为目录 glob 无需改。自检：13 文件花/圆/方括号全配平、顶层声明无重复、本机无 swiftc 未编译，需云端冒烟确认。
- tools/check_luts.py 与 bake_luts.py 的 FilmStock.swift 路径同步改 CameraTypes.swift，check_luts 实跑通过（exit 0，警告 14 条同前）。

## 续批四十（2026-12-28 拆包确认后真机反馈 9 项，按模块修）
1. 风格缩略图首开空（AppState/GlassComponents）：渲染底图中心裁切后归一 extent origin 到 (0,0) 再逐款 process，createCGImage 用原点矩形；单款出空图回退底图占位、整批空记 BootLog；新增 plainThumbnail 垫图，StyleThumbnailStrip 首帧无缓存/编辑现算中先垫无滤镜小图，风格渲染回来覆盖。抽屉与编辑页同路径。
2. 浅色模式（AlbumManager/GlassComponents/EditView）：相册网格 ScrollView 背景写死 Color.black 改 Color.appBackground（空相册浅、有照片黑的根源）；LiquidGlassSurface 新增 forceDark（默认 true 拍摄面不变），编辑面板传 false 跟随外观——恒深色曾把文字逼白、玻璃面随系统变浅，白字压浅底看不清。
3. 引导确认键无反应（CameraView）：删整卡 simultaneous 下滑手势抢单点；确认键改实色落日橙胶囊 + 全宽 50 高 + contentShape + plain 样式，跳过键补 contentShape；引导文案同步删「风格」按钮说法。
4. 4K120 闪退试无 HDR（VideoRecorder）：applyVideoFormat 内 effectiveHDRAllowed = hdrAllowed && option != .uhd120，120 档不选 HLG format、不切 HLG 色彩空间、不开 isVideoHDREnabled，writer 输出随 queueVideoHDRMode=.sdr 走 8-bit 420 且不保留动态 HDR 元数据；makeWriter120 强制 effectiveHDR=.sdr 双保险（不声明 Main10/HLG/PreserveDynamicHDRMetadata）；进视频/切档 toast 明示「4K120 SDR（原生不支持 HDR）」。档位保留，4K60 及以下 HDR 不变。真机若仍崩，下一步砍档或查崩溃日志新栈。
5. Live 无震动+合成闪退（CameraView/AppState/LiveCapture）：按下即 prepareMedium+impact 且不被 isCapturing 守卫挡；双震从定时 1.6 秒改合成真正完成时触发。合成防御：BootLog 检查点（begin/synthesize begin/abort/dims/done）、片段 adj.aperture=16 不逐帧景深、尺寸钳 16–1920、AAC 参数钳制+码率、像素缓冲改用 adaptor.pixelBufferPool、音频 timing duration/decode 归一（invalid duration 带进 CreateCopy 后 append 抛异常面）。静图保存路径不变。
6. 相册大图不能左右滑（AlbumManager）：Live 长按播放手势删 sequenced DragGesture(minimumDistance: 0)（落指即识别、simultaneous 仍抢分页横滑），改纯 LongPressGesture，滑动完整交分页；scrollDisabled 只锁当前放大页，滑到新页清旧页放大锁防残留锁死。
7. 信息卡滤镜名截断（AlbumManager）：Label 改 HStack 图标+Text，Text lineLimit 2 + fixedSize 纵向、整行 maxWidth infinity 左对齐 + layoutPriority，Spacer 不再把标题压成一字。
8. 删多余「风格」按钮（CameraView）：六点面板顶栏删按钮（面板内已有相机条+风格条）；抽屉保留自定义调色板，入口改风格条「自定义」openFilmDrawer(palette: true)，openFilmDrawer 新增 palette 参数；引导/VERSION/App 内文案同步。
9. 相机条长按框中框（CameraView/GlassComponents）：六点面板与样片页相机条按钮改 interactive:false 玻璃、删描边 overlay、plain 按钮样式，横滑功能不变。
- VERSION/App 内 1.0.2 亮点同步：4K120 SDR、Live 合成完成双震、相册左右滑/浅色跟随/缩略图首显/删多余按钮。未动：油润/滤镜色彩、液态玻璃拍摄面、视频纯原生、像素档、拖选状态机。
