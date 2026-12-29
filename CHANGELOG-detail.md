# Lueur 版本介绍（原名 Lumen Film）

## 1.0.3 续批七十六（2026-12-29，待冒烟+真机）
1. 改名 Lueur：桌面名/文案/水印/署名全换，工程名与 Bundle ID 不动；口号 Capture the light. / 让每一道光，都有自己的表达。/ 一款更懂光的相机应用。
2. 三层声明：LICENSE+README+应用内版权与品牌无关声明。
3. 设置页精简 8→6 卡，默认只展开外观其余折叠；品牌卡放设置页最上方，代码绘制深浅自动切换。
4. 启动动画：落日升起+横线依次亮+口号胶囊淡入+底部署名，点按跳过，不阻塞相机。
5. 全局控件统一：胶囊导航轨道48气泡38、圆钮36热区44、主操作68×38、卡片选择钮44、弹窗同系统风格、拉杆同组件；调整面板去分界线，Halation 改名光晕。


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

## 续批四十一（2026-12-28 真机反馈 4 项，按模块修，未发）
1. 相册大图仍不能左右滑（AlbumManager）：真凶为 ScrollView 分页与页内 simultaneous DragGesture（未放大下滑/上滑）+长按+双击及全屏 chrome 覆盖层抢识别，续批四十只删了长按 sequenced drag 不够。改父级单一 DragGesture 手工分页（轴锁定：横滑切页带首尾橡皮筋/预测量、竖下滑关闭、竖上滑信息卡），只渲染当前±1 页、其余占位保偏移，宽 HStack 锚定左上保分页数学；页内拖动只剩放大平移，双击/捏合/Live 长按保留；chrome Spacer 全部 allowsHitTesting(false) 不挡分页触摸；删 currentID/scrollPosition 路径。
2. 风格缩略图偶发灰格（AppState/GlassComponents）：根因多重——generationKey 不含底图身份，底图后到不重跑；底图缺失重试仅 precache 且 4 轮耗尽即弃；预热与缩略图条并发渲染同一 CIContext 偶发出空图；垫图只在 onAppear 且 plain 失败无兜底。修：key 带底图 ObjectIdentifier、重试 8 轮×400ms（编辑页底图缺失同重试）、render 串行锁、seedPlainThumbnails 抽函数 onAppear+refreshToken 变化补垫、plain 失败垫固定样片原图、视图层 precache 缺图直接显示样片原图，永不灰格。
3. 砍 4K120（CameraTypes/CameraView/VideoRecorder/CameraControl）：Fu 确认。删 VideoFormatOption.uhd120 档位与菜单项，fps 最高 60，视频最高 4K60 HDR；queueUsesWriter120 恒 false、wantWriter 恒 false、wantMovie 纯视频恒挂 movieOutput，writer120 代码保留但永不启用（安全优先，不大删录制管线）；toast/HDR 分支删 120 特判，effectiveHDRAllowed 回归 hdrAllowed。VERSION/App 内亮点同步。
4. Live 仍闪退+无震动（LiveCapture/CameraView/AppState）：震动改重震 livePress + 进 Live 模式 primeLive 预热 + 合成完成重震/中震/成功通知三路（间隔 0.18s）；合成防御续加：视频 append 未就绪宁丢帧绝不硬 append（ObjC 异常面）、音频 duration 改单样本时长且与上一段尾部重叠跳过、metadataInput 改视频写完后 markAsFinished、静图物化从主线程移 liveQueue（CIImage 持缓冲引用安全）、新增 still materialized/video appended/audio done 检查点日志定位下次崩点。无新崩溃日志，属防御性修复，真机复现看 BootLog 最后一行。
- 未动：油润/滤镜色彩、液态玻璃、像素档、拖选状态机、保存管线、4K60 及以下录制。

## 续批四十二（2026-12-28 彻底删除 4K120 writer 管线，未发）
- Fu 确认删除：续批四十一只删档位/菜单并禁用 writer，本批按清理清单整套删除——CameraControl 删 writerVideoOutput/writerAudioOutput/writerQueue 与全部 writer120* 状态、queueUsesWriter120/isWriter120Active/configureWriter120Output，recordOutputReady 只认 movieOutput，reconcileRecordOutputs 简化为纯视频只挂 movieOutput、Live/照片卸下，applyConnectionSettings/applyStabilization 删 writer 连接，sessionInterrupted/deviceOrientationChanged 删 writer 分支，帧回调删 writer 样本直通。
- VideoRecorder 删 armWriter120/makeWriter120/appendWriter120Video/appendWriter120Audio/failWriter120/finishWriter120 全函数，toggleRecording/startRecording 只走 movieOutput（HEVC/HDR Main10/杜比元数据下发不变，最高 4K60 HDR），ensureRecordingAudioInput/ensureLiveAudioInput 删 writerAudioOutput 互斥分支（麦克风+movieOutput 同事务挂齐、录制入口不改会话配置的续批三十七防闪退口径不变），删无用 AudioToolbox import。
- 菜单无残留：VideoFormatOption 仅 hd30/hd60/uhd30/uhd60，videoFormatMenuCard 仅四档（续批四十一已删，本批复核）。LiveCapture 的 AVAssetWriter 是 Live 合成管线，非 4K120，保留不动。
- 自检：writer120/writerVideoOutput/writerAudioOutput/writerQueue/queueUsesWriter120/isWriter120Active/configureWriter120Output/uhd120 全仓 Swift 零引用；括号配平与 check_luts 见本批报告。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟打包。

## 续批四十三（2026-12-28 液态玻璃三项优化，未发）
- LiquidGlassSurface 主题/垫层：新增 padOpacity——拍摄面 forceDark 恒深色与深色外观保留极轻黑垫 0.10 保白字；编辑面板 forceDark=false 且浅色外观时黑垫为 0，免白底面板发灰发脏。叠层顺序不变（暗垫贴内容、玻璃在外只管折射高光）。
- 圆角收敛两档：新增 GlassRadius.small=22（小控件/编辑面板）/ large=32（大浮层/抽屉/菜单卡），胶囊仍 999。CameraView 六处面板 28/30/32/34 归 large、20 归 small；EditView 22 归 small；LiquidGlassSurface 默认值改 GlassRadius.large。
- clear 玻璃限定：全仓复核 clearGlass:true 仅 LiquidDragBubble 一处（.5/1×/模式极短标签），带文字按钮本就全走 regular；clearGlass 注释明示禁用范围，防后续误用。
- 未动：玻璃材质/染色/interactive、容器 spacing、拍摄面恒深色、其余功能。本机无 swiftc，未构建未上传。

## 续批四十四（2026-12-28 相册大图手势手感微调，未发）
- AlbumManager PhotoViewerView.pageDragGesture(pageWidth:) 按 GPT 手感诊断微调：首尾橡皮筋由线性 0.35 改渐近阻尼 rubberBand（仿 UIScrollView，起步约 0.55 倍跟手、越拉越沉、上限一屏宽）；横滑翻页阈值加宽度兜底——慢拖 max(60, 屏宽×0.28) 或快扫预测量 max(140, 屏宽×0.45) 才翻页，轻微斜滑/停顿调整不误翻；回弹弹簧 response 0.38→0.32、damping 0.88/0.85→0.95（分页与下滑关闭回弹同档，减少拖泥带水）。
- 轴锁定延后：DragGesture minimumDistance 仍 12，但位移满 16pt 才锁横/竖轴并锁死本轮方向，防中途抖动串向；新一轮手势 onChanged 清 pageSwipeUpFired 残留，横滑时清 dismissOffset、竖滑时清 pageDragX，状态互斥。
- 放大态整手势短路：zoomedIndex 非 nil 时 pageDragGesture onChanged/onEnded 直接返回（旧版只挡当前页），横滑分页、竖滑关图、上滑信息卡全不接，捏合松手不误关、放大平移不误切；urls 为空同守卫。
- 未动：竖滑关图阈值 110/预测 220、上滑信息卡 60、页内双击/捏合/Live 长按/放大平移、chrome 层级与信息卡。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟打包；真机验首尾橡皮筋、慢拖/快扫翻页、放大后竖滑不误关。

## 续批四十五（2026-12-28 相册大图 onEnded 状态收口，未发）
- AlbumManager PhotoViewerView.pageDragGesture onEnded 顶部统一收口：先快照 axis/pageSwipeUpFired 再清 pageDragAxis 与上滑标记；横/竖分支互清对侧偏移（横滑清 dismissOffset、竖滑回弹清 pageDragX、关图前清 pageDragX），未锁轴轻触双偏移弹簧兜底归零，斜向试探/手势打断不留残影。
- 放大/空相册守卫兜底双清：zoomedIndex 非 nil 或 urls 为空时 onEnded 同时清 pageDragX 与 dismissOffset（旧版只清横向），捏合松手残留竖向偏移不串下一轮。
- 首尾索引守卫：横滑目标页=当前页（首尾越界或未过阈值）时只弹簧回弹偏移、不写 currentIndex 走切页分支，免同值赋值与偏移归零同帧跳帧；真翻页路径不变。
- 上滑信息卡与下滑关闭互斥：onChanged 开卡前双偏移归零，本轮已开卡后同手势下拖不再积 dismissOffset；onEnded 快照 swipeUpFired 时只归零偏移直接返回，绝不走关图/回弹分支，信息卡不被拉扯。
- 未动：续批四十四阈值/橡皮筋/弹簧参数、竖滑关图 110/预测 220、上滑 60、页内双击/捏合/Live 长按/放大平移、信息卡本体。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟打包；真机验快划翻页、首尾回弹、上滑开卡后连拖、竖滑关图后立刻重开无残留偏移（建议 0.25x 慢动作录屏）。

## 续批四十六（2026-12-28 拖动气泡液态玻璃形变收口，未发）
- 按 GPT 排查三因照做（GlassComponents/CameraView）：撤双重形变——变焦/模式气泡外部果冻 scaleEffect（横 1.34×/纵 0.85×）+速度弹簧拉伸（zoom/modeBubbleStretch 状态整删）+scale 转场全撤，thumb 按下 1.08/1.06 外部缩放同撤；按下/松手只剩 0.18/0.15s 淡入淡出，拖动跟手无动画，方向拉长/触点隆起/回正全交原生 interactive+clear 玻璃。注：椭圆果冻拉伸为续批三十四 Fu 要求，本批按 Fu「按他说的照做」撤下，真机若觉气泡太圆再议。
- 描边/阴影跟形变：LiquidDragBubble 色散角向描边+白描边+外阴影 iOS 26 全撤（原生 clear 自带边缘折射高光，硬描边不跟轮廓），仅旧系统降级保留定义轮廓；模式 thumb 白描边 overlay 整删。泡内标签小阴影保留保可读（非轮廓阴影）。
- 容器作用域：审计发现 LiquidGlassContainer 此前零调用、胶囊与气泡不在同一 GlassEffectContainer；变焦/模式胶囊 ZStack 整组套 liquidGlassContainer()（spacing 8），气泡与胶囊同作用域靠近先融合再分离。旧系统容器透传、降级描边阴影不变。
- 未动：点选类 scaleEffect（预设/画幅/编辑页签选中强调、TapPressButtonStyle 按压反馈、风格条选中）非拖动形变不在本批范围；胶囊档位/吸附/震动/切倍率切模式逻辑、气泡尺寸标签位置。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟打包；真机慢动作拖变焦/模式胶囊验融合/拉长/回正、气泡不被容器裁切、标签可读。

## 续批四十七（2026-12-28 单一胶囊滑块，方案1，未发）
- Fu 截图实证模式气泡穿模/叠字/边缘发浑，选方案1收口：CameraView 模式胶囊与变焦胶囊删 64pt 上抬 LiquidDragBubble（GlassComponents 结构体整删，全仓零引用，clearGlass 参数保留无调用），只留轨道内单一 thumb——轨道高 48、thumb 高 40（上下各 4 呼吸边，模式宽 70/变焦宽 40），静止无独立大圆球、拖动不越轨道上下缘。
- 拖动 thumb 极轻微胀 scaleEffect 1.04（高 41.6 仍在轨道内），跟手无动画；按下到位与松手吸附统一弹簧 response 0.30/dampingFraction 0.90，thumb 与选中态同步吸附无二次跳回（旧 0.18/0.15 easeOut 淡入淡出撤）。
- 文字恒清晰：删拖动档单档淡出（opacity 0.2）与 thumb 退淡（0.35），三档/四档文字全程可见，选中落日橙、未选中白 0.9；相邻文字不被气泡折射裁切出字根。
- 未动：档位/中心 clamp/跨档震动/即时切倍率/松手切模式与录制合成锁定、liquidGlassContainer 作用域、其余玻璃与功能。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟打包；真机验静止/拖动/松手三态与横滑切 Live/视频指示器不跳出轨道。

## 续批四十八（2026-12-28 全 App 玻璃统一收口，未发）
- 设计令牌：GlassRadius 补 control=16（小按钮/菜单项）/capsule=999（工具条/轨道/Toast），与 small=22/large=32 成四档；全仓散值圆角 14/16/18/20/28 全部归令牌（liquidGlass 与 contentShape 同步），Toast 本就全胶囊、Sheet（设置/样片/版本）presentationCornerRadius 统一 large。新增 AppIcon 令牌（toolbar 17/small 15/large 44）+ appIcon() 修饰（semibold）：相册/编辑关闭导入返回、顶栏斜杠叠图标由 bold 归 semibold，引导/占位/空相册大图标由 light 归 medium；文字 bold（档位/数值/倒计时）非图标不改。
- 二级菜单同容器：审计发现 CameraView mainScene 注释写大容器但实际未套——顶栏触发钮与 topMenuPanel/胶片抽屉/六点面板此前不在同一 GlassEffectContainer。mainScene ZStack 整组套 liquidGlassContainer(spacing:8)（取景/快门/缩略图不套 glassEffect 不受影响，变焦/模式内层容器为子作用域）；相册页（顶栏/多选底栏）、大图页（chrome/信息卡）、编辑页（顶栏/面板/页签）同法整组套容器。
- glass-on-glass 收口：二级菜单 segmentButton 由玻璃改实色底（选中落日橙底黑字/未选 appFill 0.14，圆角 control）；信息卡徽标由玻璃改实色 Capsule 底（注释原写实色、代码却套玻璃，本批对齐）。面板内其余选中芯片（预设/相机条/风格条）保留轻玻璃选中态，未全改实色防观感跳变，真机再议。
- 落日橙范围：liquidGlass tint 中央收敛——iOS26 glass.tint 改 tint.opacity(0.55)、旧系统染色层 0.40→0.22，整块玻璃不再重染发闷，激活态靠落日橙文字/图标本身；主操作胶囊（完成/保存/导出/编辑）仍轻染可辨。旧系统降级描边渐变 0.45/0.08/0.25→0.28/0.05/0.14、阴影 0.35/r14→0.22/r10，暗角不出生硬白边。
- 审计清单（liquidGlass 引用数）：CameraView 48、GlassComponents 19、AlbumManager 18、EditView 9、AppState 6，其余文件 0；clearGlass 全仓零调用（带文字控件无 clear）。未动：功能逻辑/手势/管线/色彩。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟；真机验顶栏菜单 morph 融合、面板内分段实色观感、主操作轻染可辨、旧系统降级边缘。

## 续批四十九（2026-12-28 拍照三头优化，未发）
- 取景对焦（CameraControl/CameraView）：新增 AE/AF 长按锁定——取景按住约 0.95 秒（0.3 秒看原图分档不冲突，松手取消计时）锁定对焦/曝光点（.locked 不支持退单次 auto 定格，手动 ISO/快门只锁对焦），成功震动+对焦框加粗+「AE/AF 锁定」标签+toast 确认；锁定期间取消 4 秒恢复连续、subjectAreaDidChange 不自动解锁，点按新点/切模式/换镜头解锁恢复连续。
- 快门手感与连拍（CameraView/CameraControl）：照片/视频 touch down 即内圆下沉 0.92+中震（旧版松手才震、无下沉），松手不重复震，Live 按下震不变；拍摄中快门不禁用不变灰，高频点按由 isCapturing 守卫吞掉。captureConfigVerified 定版标志：reconcile 成功后连拍不再每张 begin/commit 重配会话，像素/RAW/光圈深度开关跨档/切模式/换镜头失效后首张重探。
- 预览轻量 vs 成片全量（FilmFilterEngine）：中间调大半径微反差（逐帧重活）改成片档独占，预览只跑曝光/LUT/曲线/守护等色彩步（颗粒/halation/暗角/漏光/质感本就成片独占，复核确认），所见色调一致、取景帧率与发热改善。
- 切模式清缓冲（VideoRecorder/CameraControl/FilmFilterEngine/CameraView）：setPipelineMode 清旧预览帧/快照/景深掩膜、进出 Live 都清环形缓冲、解锁 AE/AF；UI 同步清对焦框/曝光小太阳/看原图/快门按下态，切回拍照不闪旧画面不带旧焦点。
- 高光保护（TextureRefiner）：色彩守护高光肩部阈值 0.80→0.78、压缩系数 0.10→0.16（回退曲线肩部 0.02→0.03 同步），逆光/夜景亮部留层次不死白，暗部不靠提亮硬拉；油润 -0.3EV 与 1→0.97 肩部不变，原生直通不碰。
- 落盘不阻塞（CameraView，审计确认+提速）：保存本就在 Task.detached(userInitiated) 后台跑（处理/编码/AppAlbum 写文件全后台），拍完可立即下一张；左下缩略图在 onCapture 即生成不等落盘，本批渲染队列 utility→userInitiated 立即出图。
- 未动：滤镜色彩性格/默认强度、油润参数、视频纯原生、Live 合成管线、像素档。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟打包；真机验长按锁定/点按解锁、快门下沉震动、连拍不卡、切模式首帧、逆光高光。

## 续批五十（2026-12-28 GPT 四块隐藏成本优化，未发）
- 油润暗光保底（CameraControl/CameraView）：帧回调每秒采样 device.iso 发布 currentISO（变化<5%不发布）；油润预设且实际档 48MP/ISO>=1600 或 24MP/ISO>=3200 置 oilyDarkHint（回落阈值 0.8 倍解除，迟滞防闪），UI 进入暗光弹一次 toast 建议切 24/12MP——只建议不自动切档，像素是用户选择。FrameState 快照补 oilyPreset/photoTierRaw，applyPhotoTier 成功即 publish。
- LUT 常驻复用（FilmFilterEngine）：CubeLUT.load 加 residentCache（键=路径+大小+修改时间，容量 32），切模式/风格只换绑定不重读重解析 .cube；同名文件替换键必变不串旧色。原有 cubeCache 字典+CIColorCube 模板 LRU 不变。
- 预览降级（CameraView）：reducedPreview 由仅面板开扩为面板开/变焦>=2x/ISO>=1600 任一触发，预览降采样 640 宽保帧率，成片仍全分辨率管线、参数变化下一帧生效不变。
- 无障碍（GlassComponents/CameraView）：LiquidGlassModifier 源头读 accessibilityReduceTransparency，开启时全 App 玻璃统一回退近实色 appBackground 0.96+轻染色+细描边（forceDark 面恒黑、编辑浅色恒白），各页面不各写降级；模式/变焦胶囊无障碍大字号时档宽高×1.25+minimumScaleFactor 0.7，文字不截断不越轨，普通字号尺寸不变。
- 落盘标记（PhotoSaver/CameraView）：EXIF UserComment=人读滤镜名+" || Lumen:"+mode/pixel(档+实际尺寸)/crop(倍率)/degraded(darkISO/none)，原生直通与处理管线两路都写（Live 静图同路 mode=live）；ShootingInfo 解析剥离标记单存 captureMarker，信息卡只显人读名，旧照片无标记兼容。
- 自检：13 文件花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容）；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟；真机验暗光 toast 只弹一次、减弱透明度面板实色、大字号胶囊不截断、信息卡滤镜名无标记尾巴。

## 续批五十一（2026-12-28 油润五刀小步调，未发）
- 旁路复核（TextureRefiner/FilmFilterEngine）：油润走主管线原片分支只进 applyOilyClean 后提前 return，恒不进 applyTexture 质感精修与 applySoftnessClarity 锐化；本批去锐化模糊混合 0.14→0.10，少压毛发高频、只卸 Deep Fusion 边缘峰，防蜡像感。
- 色噪/亮噪分离（新增 oilyChromaKernel，成片档）：亮度恒取原图（底噪颗粒/发丝全保留），色度按亮度在原图与小半径（长边 0.12%）模糊图间混合——暗部保留原色度 0.25 压紫绿彩噪斑，中高亮 0.85 保色彩分离与肤色；不整体降饱和。核不可用跳过不失效，预览不跑（保帧率）。
- 高光软肩：油润影调曲线 0.5→0.495、0.75→0.725、1→0.96（旧 0.5/0.73/0.97），高光慢收口不硬切白，黑位锚定与暗部压实不变，-0.3EV 不变。
- 微反差小半径低量：unsharp 半径长边 0.8%→0.35%、量 0.10→0.07，只动中高频局部过渡（皮肤/布料立体咬合），不拉大反差、无边缘白边、暗部噪点不放大。
- 色彩分离/中性肤色：饱和 0.96→0.98、对比 1.02→1.015（少压色分离、少手机 HDR 感），不移色相；复用色彩守护低量 0.30 收过饱和暖色与暗部串色，预览同步影调/色彩/守护步。
- 一变量纪律：本批五项均为小步量级，真机同机位对照原生/油润48MP/油润24MP（发丝/睫毛/亮部边缘/暗部过渡）后再定下一刀，不叠加拧。自检：13 文件花括号全配平；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟。

## 续批五十二（2026-12-28 流畅优化，未发）
- 变焦发布合并（CameraControl）：捏合每步发布 zoom 让整个拍摄页每步重算，改 publishZoom 封顶约 30Hz+最新值尾随补发，松手最终倍率精确；设备 videoZoomFactor 本身不节流立即生效，变焦胶囊 thumb 由拖动坐标驱动不受影响，参数立即生效口径不变。预览帧回调本就封顶 60fps+同帧同参跳绘+面板/高倍/暗光降采样（复核确认），本批不动防参数延迟回归。
- 直方图快照移后台（CameraView）：histogramLoop 旧版在主线程 snapshotFrame 渲染 480px 快照，每 0.7 秒卡一小下；改快照+统计全在 utility 后台（snapshotFrame 自带锁），主线程只收 bins 且变化明显才发布（原口径不变）。
- 相册打开编辑去主线程重活（AlbumManager）：open() 读文件/CIImage 解码/EXIF+GPS+Live 标识解析/景深 sidecar 全移后台，DepthSidecar.load 由连读五次同一 JSON 改只读一次（depth/matte 图各取一次），主线程只组装 CapturedPhoto；读图失败清 live-edit 临时副本口径不变。
- 相册拖选去重（AlbumManager）：indexAt 改 path->下标映射单趟扫（旧版每可见格子 firstIndex 线性找，拖选每帧 O(格子×总数) 且每帧调两次）；同格内移动跳过重建选中集与自动滚动（lastDragIndex 门控，锚点/松手重置）；autoScroll 改收现成 index 且 min/max 单趟不建临时数组。拖选语义/震动/边缘滚动不变。
- BootLog 常驻句柄（FilmCameraApp）：旧版每行查目录+开文件+seek+关文件，切模式一串检查点在会话队列同步十余次文件往返拖慢模式切换；改句柄常驻每行一次 write（已写数据在内核缓冲，崩溃检查点不丢），句柄失效重开一次再写。日志格式/路径不变。
- 未动：预览管线与参数生效路径、滤镜/油润色彩、玻璃、手势阈值、录制/Live 管线、缩略图缓存策略（共享解码+预取复核已完备）。自检：13 文件花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容）；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟；真机验捏合变焦跟手且松手倍率准、直方图开着不卡、相册点编辑不卡、拖选连选顺滑、切模式响应。

## 续批五十三（2026-12-28 版本号升 1.0.3，未发）
- Fu 定版：本次大批（续批四十一至五十二）版本号由 1.0.2 升 1.0.3。MARKETING_VERSION 同步 project.yml 与 project.pbxproj（Debug/Release 两处），CURRENT_PROJECT_VERSION 维持 1；Info.plist 走 $(MARKETING_VERSION) 变量无需改，AppState 版本兜底文案同步 1.0.3。
- VERSION.md 与 App 内版本页新增 1.0.3 用户向亮点（简化口径，只写亮点不写代码级修复）：液态玻璃单一胶囊滑块、相册大图滑动、风格缩略图首显、视频最高 4K60 HDR、Live 按下震/合成双震、拍照优化（长按锁 AE/AF/快门反馈/油润高光）、流畅；1.0.2 及更早版本介绍保留在下方。App 内 1.0.3 默认展开、1.0.2 收起。
- IPA 交付文件名同步为 LumenFilm-1.0.3.ipa（保留 .ipa 后缀）；云端产物仍为 FilmCamera-unsigned.ipa，下载后改名交付。本批只改版本号与文案，未构建未上传，等 Fu 说发再冒烟打包。

## 续批五十四（2026-12-28 发布兜底，未发）
- 保存失败恢复队列（PhotoSaver 新增 SaveRecovery + CameraView 接线）：旧版三条保存失败路径（原生直通写失败/编码失败/处理管线写失败）只弹 toast、成片在内存里直接丢。现失败先把成片（编码失败退系统原文件）+RAW+Live 副本+标记清单（滤镜名含落盘标记/Live 标识/GPS）暂存 Documents/PendingSaves/<UUID>/，toast 改「保存失败，已暂存待自动恢复」；下次启动 handleAppear 后台 retryAll 逐条重试入 APP 相册，成功删暂存并提示恢复张数，仍失败保留等下轮。队列上限 20 条超限删最旧（LumenConstants.saveRecoveryMaxEntries），暂存本身失败（真没空间）才只弹失败。景深 sidecar 不进恢复包（重试后光圈重调不可用，成片/RAW/Live 本体不丢，如实说明）。快门不被保存阻塞口径不变（保存全程 detached 后台，isCapturing 各失败/超时/解码路径复核均复位+errorMessage，不卡死）；导出系统相册失败原文件仍在 APP 相册可重试，权限拒绝有明确报错（复核确认）。
- 元数据闭环补字段（PhotoSaver.captureMarker/CameraView）：落盘标记新增 aspect（独立画幅裁切，与倍率 crop 分开记，旧版注释写了画幅实际没写）与 backlight（油润/胶片固定逆光软肩记 fixedCurve、原生直通记 none；自动门限待四类样张卡阈值后再细化 applied/none，不假装已检测）。模式/像素档+实际尺寸/倍率/暗光降级原有字段不变，旧照片无新字段兼容（标记为不透明串、信息卡只显人读名）。导出侧复核：creationDate=EXIF 拍摄时刻、location=EXIF GPS、相机/镜头/ISO/焦距/EV/快门全量读回重嵌、Live 标识逐项校验，信息卡与系统相册读数同源。
- 调试开关隔离（FilmCameraApp）：新增 DebugFlags 单一出口，BootLog.verbose 详细检查点仅 #if DEBUG 写、Release 零开销；高频非关键三处（方向变化/变焦/曝光偏置，拖动连发）由 write 降 verbose。BootLog.write 崩溃检查点保留全构建——侧载包靠它定位闪退，是产品诊断非调试残留。全仓审计：无 print、无调试叠加层/水印/帧率探针、无未接线 LUT 路径。
- 常量单一来源审计（CameraTypes 新增 LumenConstants）：跨文件散值收拢——油润暗光 ISO 阈值 1600/3200（CameraControl）、预览降级 ISO 1600（CameraView）、恢复队列上限 20，调用处引用不写散值。既有单源复核：GlassRadius/AppIcon（GlassComponents）、markerSeparator（PhotoSaver）、像素档位（PhotoResolution）。未做大重构搬家，防修 A 坏 B。
- 自检：13 文件花括号全配平；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟。真机验：存储将满/权限拒绝连拍快门不卡、失败暂存后重开 App 自动恢复入册、信息卡滤镜名无标记尾巴、导出三档样张尺寸/倍率/时间/位置一致。

## 续批五十五（2026-12-28 深处盲区收口，未发）
- 会话打断/回前台恢复（CameraControl/CameraView）：sessionInterrupted 解析 interruption reason 并置 isInterrupted+isRunning=false（旧版只打日志，预览冻结但按钮装作能点）；interruptionEnded 重启后只有 session 真 running 才清打断态（后台结束时启动被系统拒绝则保留，不假装恢复）；runtimeError 自愈成功同步清打断态。新增 recoverSessionIfNeeded：CameraView scenePhase 回 .active 必校验 session 真在跑（错过中断结束通知也能自愈）、补后台期间错过的设备方向到连接（录制中不改配置）、系统设置里刚打开相机权限自动 start、刷新左下相册缩略图防漏刷；进后台/.inactive 取消倒计时/Live 长按/AE-AF 长按计时并清快门按下/看原图瞬态，不留回前台自动触发。打断期间取景叠「相机被系统打断，恢复中…」提示，拍照/Live/录制入口明确拒绝并提示，不吞按。
- 热降级连拍节流（CameraControl/CameraView/LiveCapture/VideoRecorder/CameraTypes）：监听 thermalStateDidChange 发布 thermalState；serious/critical 时预览自动降采样（并入既有 reducedPreview）+ toast 一次；thermalCaptureGate 节流连拍最小间隔 serious 0.7s/critical 1.5s/低电量 0.4s（LumenConstants 单源），单张与间隔够久恒放行，高频连按拒绝并 5 秒节流提示，不排队积压成片处理与后台保存防系统发热杀任务；Live 合成同口径节流，视频录制不拦（用户明确意图）只提示可能降帧。
- 方向对齐审计+一处修复（EditView）：成片 applyOrientationProperty 一次转正、保存像素 orientation=1、相册/左下缩略图 ImageIO WithTransform、回前台补连接方向，口径一致复核无双转。修复 RAW 编辑方向默认值：EXIF 缺失/非法旧版默认 6，横拍 RAW 无 EXIF 时先转竖再被宽高比兜底转一次成倒置；改默认 1（不猜）+ EXIF 值 1...8 校验，缺失时靠与成片宽高比对齐补转。
- LUT 校验兜底（FilmFilterEngine/CameraView）：CubeLUT.parse 新增校验——带 LUT_1D 表或 DOMAIN 非标准 0..1 直接判无效（CIColorCube 只认纯 3D 标准域，硬套错色/发黑），数值绝对值 >4 判无效；原有维度 2...64、格点数精确、有限值、64MB 上限不变。内置 13 款均为 33^3 标准域已逐个核文件头，不误杀。load 缺失/损坏打 BootLog 并退原图（apply 本就 nil 回退原图，不黑图不崩）；启动加载内置 LUT 缺失/损坏时 toast 明示「部分滤镜文件缺失，已用原图」，不静默；用户导入无效文件只记日志不每次启动弹（导入当下已有校验提示）。
- Info.plist 权限文案对齐实际功能：相机「拍摄照片、Live Photo 和视频」、相册读「导入套滤镜+保存照片/Live/视频」、相册写「保存照片、Live Photo 和视频」、麦克风「为视频和 Live Photo 录制声音」；运动（水平仪）/位置（照片和视频、可关）原文已对齐不改。UIFileSharingEnabled 保留（Documents 放导入 LUT/看 crashlog 的既有用途），竖屏锁定保留（UI 竖屏、成片方向靠设备方向感知）。
- 死代码审计与清理：全仓声明引用扫描后删除零引用孤立入口——Haptics.prepareLight/prepareMedium、LiveStabilizationLevel.rank、FilmProcessor.drawWatermark/drawDateStamp 旧兼容入口、GlassIfModifier/liquidGlassIf、MarkPosition.uiIsTop、PhotoSaver.embeddingLiveIdentifier/embeddingGPS/saveStill/SaveRecovery.pendingCount（同类活路径 embeddingMetadata/save/saveVideo/movieWithLiveIdentifier 不动）。保留说明：手动 ISO/快门 setter 当前无 UI 调用（曝光面板已撤），但 applyManualExposure 是切格式/视频时恢复连续自动+EV 重申的活路径且 queueManual 检查散布对焦/AE-AF 逻辑，整链删除风险大于收益，本批不拆；livePhotoEnabled 恒 false 兼容字段与 queueLiveEnabled 防抖搜索快照仍在用，不删。协议/委托回调（captureOutput/fileOutput/makeCoordinator 等）为系统调用不算死代码。
- 自检：13 个 Swift 文件花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容，未新增）；tools/check_luts.py exit 0，14 条既有警告同前；死代码符号全仓零残留复查通过。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟打包。上传清单（与续批四十一至五十四合并去重）：FilmCamera/CameraControl.swift、CameraView.swift、CameraTypes.swift、LiveCapture.swift、VideoRecorder.swift、FilmFilterEngine.swift、EditView.swift、GlassComponents.swift、AppState.swift、PhotoSaver.swift、Info.plist + 根目录 CHANGELOG-detail.md。真机验：来电/控制中心打断后预览自动恢复且打断中快门有提示、切后台回前台不黑屏、连续拍 48MP 发热时连拍被放慢有提示且单张照常、横拍 RAW 进编辑方向正确、删/改坏一个导入 LUT 不黑图。

## 续批五十六（2026-12-28 胶片真实度五点小步调，未发）
- 先软肩再 LUT（TextureRefiner 新增 applyPreLUTShoulder，FilmFilterEngine cubeLUT 路径调用）：进 3D .cube 前极克制高光肩压缩（0.5→0.498、0.75→0.735、1→0.955，拐点前置缓降），防 iPhone 成片亮部冲顶直喂查表算成发灰/偏紫/塑料死白；中灰以下恒等不碰通透肤色。非 LUT 路径已有 stock.toneCurve 肩部不叠加；强度混合后色彩守护肩部收尾不变，两层量小不叠爆。预览/成片同曲线。
- 影调分区（新增 tonalZonesKernel/applyTonalZones，主管线 9.25 步、色彩守护之后）：拆三段不做全亮度统一调色——暗部轻冷/中性底（向 lum×(0.97,1,1.04) 混 0.10×强度，黑位仍锚 0）、中灰极轻补饱和（×(1+0.04×强度) 保肤色微反差）、亮部向中性微暖收口（lum×(1.02,1,0.97) 混 0.12×强度抑高光色偏）；量随实际强度缩放、强度 0 恒等，黑白风格跳过不染色，核不可用原样返回。预览/成片同参。
- 颗粒亮度门控+分辨率缩放（grainKernel/主管线第 10 步）：本已 LUT 后、落盘前单色亮度加权，本批极值衰减加深——钟形收窄（0.05–0.38 升、0.62–0.95 降）且权重下限 0.25→0.12，中灰最明显、极黑/纯白约 1/8 防暗部彩噪感；缩放由宽/1400 改长边/1800，横竖幅与 12/48MP 颗粒占画面比例一致不糊块。颗粒仍仅成片叠（取景逐帧种子会闪烁且耗帧率），缩放公式同源。
- 暗角克制（主管线第 8 步）：CIVignetteEffect 强度系数 0.7→0.55、半径 0.75→0.85 长边，宽半径低强度只收视线；默认 adj.vignette 0.04 本就近乎无感，用户调高也不露重黑边滤镜感。仍仅成片。
- 预览/导出同源同参复核：色彩步（LUT 前软肩、LUT 本体常驻句柄、黑位锚定、强度混合、色彩守护、影调分区）预览与成片共用同一 processImpl 同参数，仅分辨率不同；颗粒/halation/暗角/漏光/质感/微反差为成片独占（取景保帧率与通透，既有口径），色调所见即所得、纹理成片更立。禁锐化口径不变（模拟相机不叠 USM，applySoftnessClarity 仅用户开锐化或机身柔化时动）。
- 协调：开工时续批五十五（深处盲区）正改 FilmFilterEngine 等文件，等其落盘稳定后基于最新版小步改，未覆盖。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟；自检 13 文件花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容）、tools/check_luts.py exit 0（14 条既有警告同前）。上传清单（与续批四十一至五十五合并去重）：FilmCamera/FilmFilterEngine.swift、TextureRefiner.swift + 根目录 CHANGELOG-detail.md。真机验：高反差窗边/灯牌亮部过渡无色块偏紫、肤色不脏黄、颗粒暗部/高光衰减与 48MP 细腻度、暗角不露边、预览与相册成片色调一致。

## 续批五十七（2026-12-28 GPT pending 全改：管线硬收口+预设外层锚点+LUT 警告，未发）
- 硬旁路分流（FilmFilterEngine/CameraTypes/CameraView）：process 入口先 sanitized 数值钳制（非有限/越界回合法域），originalMode 直接分流新抽出的 processOriginal（油润干净向+光圈+斑马纹），永不进胶片 processImpl、不靠参数归零假旁路；normalizedForOriginal 清强度/颗粒/质感/调色板/对比饱和/暗角/漏光残留作第二道保险，直调 processImpl 带 originalMode 记降级日志退原图。切回原生/油润预设 clearFilmResidue 清 UI 侧残留，切胶片强度回该款默认不带零强度。
- 预览降采样前置+位深（FilmFilterEngine/CameraTypes）：process(preview:) 进色彩映射前先收到 960 宽（取景层已降 640/854 不重复缩，焦点归一化/深度按 extent 对齐不串位），成片全分辨率；CIContext workingFormat 改 RGBAh 半浮点中间缓冲，LUT 前后不反复转 8-bit（理光正片灰阶跳/天空肤色断层收口），最终 HEIF/JPEG 仍显式 RGBA8 收敛。强度混合在半浮点完成非低位深插值（A/B 放大器排查：输入不覆盖内嵌 ICC、sRGB 工作空间由 CIContext 声明 P3 正确转换、strength 为 mix(原图,LUT结果) 公式不变、gain map 合成时机见下）。
- HDR gain map 冲突拦截（FilmFilterEngine）：processPairs 登记补 stockID/uiStrength/originalMode，成片登记在 process 内即时完成；重风格（理光正片/P9 鲜艳/诺基亚浓/富士 CC）强度>=0.75 或任意胶片强度>=0.85 时 renderHEIFData 显式降级纯 SDR（记单行日志，调用方回退 JPEG/HEIF 静图不丢图），中强度走既有逐像素补偿保留 HDR，原片/纯转码不拦截。
- CubeLUT 硬校验+并发（FilmFilterEngine）：apply 前校验维度 2...64 与数据长度=dim^3×16 字节，坏表退原图+限频单行日志；parse 串行锁+双检缓存（前台预览/后台成片同载只解析一次，读缓存短临界不阻塞帧）；parse 收紧——重复/非法 LUT_3D_SIZE、数值行非恰 3 个有限数（NaN/Inf/残行整表无效防格点错位）、数值绝对值>2 判无效，DOMAIN/LUT_1D 校验不变，内置 13 款 33^3 标准域 0...1 不误杀。
- 预设外层锚点（CameraTypes/TextureRefiner/FilmFilterEngine）：十三款 saturation/contrast/toneCurve 不再全平——按九机型表阻尼映射（.cube 已烘焙性格，外层只补约 1/3 量防叠双份死黑/肤色脏）：诺基亚中偏硬微降饱和、哈苏中偏柔长肩、5s 略淡、理光正片外层小补（LUT 强 S 线回拨）、富士 CC 低饱和灰/CN 暖/NN 柔、P9 德味对比。LUT 路径在 LUT 后依次套外层对比饱和+机型软肩曲线+stockAnchors 核（诺基亚暗部去色度 shadowChroma 0.5/0.3 收浓灰偏、富士 NN 黑位锚定 0.6 清灰雾、理光负片 0.2），非 LUT 路径用同一组字段不重复叠；量随强度混合缩放，预览/成片同参。
- LUT 警告四项收口：哈苏高光裁切 17%——highlightShoulder 机型倍率（哈苏 1.7/1.6、5s 1.5/1.4、诺基亚 1.2/1.1、理光正片 0.9）放大 LUT 前软肩+外层曲线肩部 1→0.95；理光灰阶跳——RGBAh 半浮点+外层 contrast 只补 1.06 不放大；诺基亚浓灰偏——暗部去色度+颗粒权重下调（grain 0.05→0.04）；富士 NN 灰偏——黑位锚定+趾部曲线 0.25→0.24。离线重采样 .cube 未做（外层修补优先，真机 A/B 后再议）。
- 强度/颗粒拆开+颗粒门控：grainAmount 改用户滑杆×机型权重（0.35+stock.grain×1.8，干净机低/纪实负片与 5s 高，旧 stock.grain 分支恒不可达已修），十三款 grain 按表重排（哈苏 0.02/P9 0.025-0.035/理光正负 0.10/0.14/富士 0.08-0.10/5s 0.28/0.16）；颗粒核极值权重下限 0.12→0.08（暗部压底防彩噪、高光衰减、中间调峰值），长边/1800 缩放与 LUT 后落盘前位置不变，核失效记降级日志走 overlay。
- 暗角机型基准+裁切锚点：FilmStock 新增 vignette 九机型表值（哈苏/诺基亚 0.06-0.08、理光 0.20-0.26、富士 0.15-0.18、P9 0.22-0.25、5s 0.10-0.14），成片有效暗角=用户值+机型值×0.30（adj=0 为明确关，缩略图不带），中心取裁切后 extent 中心与 EXIF 转正方向同源，竖/横/独立裁切不偏心；宽半径低强度口径不变。
- 背压/热限流/保存解耦（FilmFilterEngine/CameraView）：新增 RenderGate 成片并发门（正常 3/serious 或低电量 2/critical 1，LumenConstants 单源），拍摄保存处理+编码+写库在后台槽内排队（快门已释放、缩略图先行、登记即时），排队深度 verbose 日志；低电量并入 reducedPreview 预览降级（热 serious/critical 既有），连拍节流既有 thermalCaptureGate 不变。失败降级可观测：LUT 缺失/无效/apply 失效、gain map 降级、stockAnchors/颗粒核失效、processImpl 误用均单行 BootLog。
- 未动：.cube 文件本体、油润参数、视频纯原生、Live 合成、玻璃 UI、像素档、强度混合公式与默认观感量级（默认强度仅干净机微降 0.65-0.66）。自检：13 文件花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容，与改前一致）；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟。上传清单（与续批四十一至五十六合并去重）：FilmCamera/CameraTypes.swift、FilmFilterEngine.swift、TextureRefiner.swift、CameraView.swift + 根目录 CHANGELOG-detail.md。真机验：哈苏/5s 逆光高光不死白偏紫、理光正片天空渐变无色带、诺基亚暗部不脏灰、富士 NN 不蒙雾、切原生/油润/胶片无残留强度颗粒、连拍 10 张保存不卡快门且发热时排队不丢图、重风格满强度导出为 SDR 不光晕、中强度 HDR 仍亮。

## 续批五十八（2026-12-28 颗粒/暗角按机身物理底子默认，未发）
- 表值（CameraTypes FilmStock.grain/vignette，语义改「默认是否启用+量」）：诺基亚 808 浓郁/自然 颗粒 0、暗角 0（大底高解析不铺颗粒抹脏）；哈苏 X2D HNCS/人像 0/0（中画幅靠影调肤色）；华为 P9 徕卡标准颗粒 0/暗角 0.12、鲜艳 0/0.14（干净底子只留极轻暗角）；iPhone 5s 古早微暖 0.06/0.14、清透日常 0.12/0.10（老机极轻）；理光 GR 正片 0.16/0.16、负片 0.24/0.22（街拍机默认带亮度门控颗粒）；富士 CC 0.14/0.16、CN 0.18/0.14、NN 0.10/0.12（胶片底子）。导入 LUT 未知底子 0/0。
- 语义接线（CameraTypes 新增 FilmAdjustments.applyStockDefaults）：切风格（CameraView stock 变化、从原生/油润切回胶片、EditView 换风格与重置参数）把机型默认写入 adj.grain/grainEnabled/grainSize/adj.vignette；已在胶片内重复点胶片不重置，保留用户滑杆。FilmAdjustments/clearFilmResidue/sanitized 的 grain、vignette 基线由 0.35/0.04 改 0/0（adj=0 即关，初始诺基亚默认与 adj 基线一致）。
- 引擎只认 adj（FilmFilterEngine）：颗粒去掉机型权重（旧 0.35+stock.grain×1.8）与 texture==.grain 门控，grainAmount=adj.grainEnabled ? adj.grain×0.9 : 0，默认颗粒可与标准/柔肤/光晕共存，亮度门控核与长边/1800 缩放不变；暗角去掉机型基准×0.30 叠加，effectiveVignette=adj.vignette，关暗角不动外层锚点与 LUT。缩略图/样片 adj 颗粒关+暗角 0 口径不变（复核仍全关）。
- 滑杆可关可开：质感颗粒滑杆（拍摄/编辑共用 TextureControlsView）setter 同步 grainEnabled=值>0.001，拉到 0 关、拉起开，干净机选颗粒档仍按原逻辑开到 0.5 手动量；暗角滑杆在编辑调整页（拍摄页本无暗角滑杆，未新增 UI），拉到 0 关、拉起开。
- 自检：13 个 Swift 文件花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容）；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟。上传清单（与续批四十一至五十七合并去重）：FilmCamera/CameraTypes.swift、FilmFilterEngine.swift、CameraView.swift、EditView.swift、GlassComponents.swift + 根目录 CHANGELOG-detail.md。真机验：诺基亚/哈苏成片无颗粒无暗角、P9 无颗粒极轻暗角、理光/富士默认颗粒暗角可见且滑杆拉 0 全关、干净机手动开颗粒有效、切原生/油润再切回胶片默认恢复、胶片内关颗粒后重复点胶片不被重置。

## 续批五十九（2026-12-28 最小改动先止血：十三款默认分档+gain map 告警守门，未发）
- FilmStock 默认值按机格拆分（CameraTypes，强度/颗粒/暗角）：哈苏 HNCS 0.46/0/0、人像 0.48/0/0（降强度+既有高光软肩倍率保肤色亮部，堵 17% 高光裁切）；富士 NN 0.50/0.10/0（先清灰雾再分色，黑位锚定不变）；诺基亚浓郁 0.62/0/0、自然 0.58/0/0（暗部去色度不变，收浓灰偏）；华为 P9 标准 0.54/0/0、鲜艳 0.58/0/0（暗角默认改 0，保德味干净，滑杆可手动开）；iPhone 5s 古早 0.60/0.06/0.12、清透 0.56/0.12/0；理光正片 0.64/0.16/0.14、负片 0.58/0.24/0.12（外层 contrast 回拨口径不变防灰阶跳）；富士 CC 0.60/0.14/0、CN 0.58/0.18/0。十三款不再全守强度 0.64-0.68；.cube 主干与外层锚点不动，颗粒/暗角仍切风格写入 adj、滑杆拉 0 即关。
- 管线顺序复核（FilmFilterEngine，未改顺序）：process 入口 sanitized 后原片/油润硬分流 processOriginal 并清残留；预览进色彩映射前降采样至 960 宽、成片全分辨率；CIContext workingFormat RGBAh 半浮点；cubeLUT 路径先 applyPreLUTShoulder 软肩再查 33^3 .cube，再外层锚点/强度混合/守护/分区；颗粒 grain=0 或未启用时 grainAmount=0 跳过 pass、暗角 vignette=0 时 effectiveVignette=0 跳过 pass，非零颗粒亮度门控+长边/1800 缩放不变；CubeLUT 常驻缓存维度/长度/NaN-Inf 校验与坏表退原图+单行日志不变；暗角开关只改 adj.vignette 权重，不重置强度/锚点/LUT。
- HDR gain map 告警守门收紧（FilmFilterEngine 新增 warningGainDowngradeStocks）：哈苏 HNCS、理光正片、诺基亚浓、富士 NN 四告警预设强度 >0.58 时 renderHEIFData 显式降级纯 SDR 并记单行日志（调用方回退静图不丢图）；既有重风格 >=0.75、任意胶片 >=0.85 降级保留。默认强度下哈苏 0.46/NN 0.50 保留 HDR 补偿，诺基亚浓 0.62/理光正片 0.64 默认降级 SDR，防 EDR 提亮放大裁切/灰阶跳/灰偏。
- 自检：十三款表值脚本核对与目标表一致；13 个 Swift 文件花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容）；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟。上传清单（与续批四十一至五十八合并去重）：FilmCamera/CameraTypes.swift、FilmFilterEngine.swift + 根目录 CHANGELOG-detail.md。真机验：哈苏逆光肤色不死白、理光正片天空无色带、富士 NN 不蒙雾、诺基亚暗部不脏绿、P9/富士无默认暗角、理光/5s 古早颗粒暗角可见且可关、诺基亚浓/理光正片默认导出 SDR 无光晕而哈苏/NN 默认 HDR 仍亮。

## 续批六十（2026-12-28 六机型真实色彩逻辑对齐，未发）
- LUT 前色彩核（TextureRefiner 新增 preLUTColorKernel/applyPreLUTColor，FilmFilterEngine 在高光软肩后、.cube 查表前调用，预览/成片同参）：肤色保护与高光软肩统一放 LUT 前——肤色区（r>g>b 中等色度中高亮）先进安全区收过量色度，强性格预设不先崩脸，辨识度靠色相分裂方向不靠谁更灰更糊。FilmStock 新增六字段 skinProtect/warmMidHigh/redYellowCap/separation/midContrast/fogClear（默认肤色保护 0.35 中等兜底、其余 0 恒等，导入 LUT 只吃中等肤色保护）。
- 诺基亚 808：暗部去色度自 LUT 后锚点核前移 LUT 前（阴影杂色不进查表放大，浓郁 shadowChroma 0.5/自然 0.3 量不变，LUT 后锚点核只留黑位锚定防双叠）；墨绿深蔚靠 separation 0.45 青绿/深蓝中等色度分离（自然 0.25），不整块黑绿。
- 哈苏 X2D 低侵略性：skinProtect HNCS 0.85/人像 0.95 全场最高，外层饱和再收（HNCS 1.01→1.0、人像 1.0→0.99），配合既有软肩倍率 1.7/1.6 与低默认强度，脸颊不死白不发绿；干净肤色准比 HNCS 更克制（饱和更低、肤色保护更高）。
- iPhone 5s 暖偏只给中高亮：warmMidHigh 古早 0.7/清透 0.3，暖意集中中亮部琥珀区、阴影保留克制灰底不染黄；古早另 redYellowCap 0.3 防暖溢出，高光硬切仍靠软肩倍率 1.5/1.4 早收口。
- 理光拆反差：正片外层 contrast 1.06→1.03、saturation 1.04→1.03，拆出 midContrast 0.55 受控中间调反差（高光/阴影两端不参与），陡 S 线不撕灰阶、天空渐变保连续；负片 midContrast 0.25+skinProtect 0.5，色相骨架与正片拉开不只靠颗粒，阴影呼吸感（抬黑曲线+黑位锚定 0.2）不变。
- 富士：NN fogClear 0.6 中灰清雾（绕 0.42 轻展开）+warmMidHigh 0.35 琥珀高光+redYellowCap 0.35，黑位锚定 0.6 LUT 后收尾不变，先清雾再分色不与 CC 撞脸；CN redYellowCap 0.7 近景人像收红黄溢出、外层饱和 1.02→1.0、warmMidHigh 0.25，青绿阴影分色不动；CC fogClear 0.2 轻清灰保冷灰纪实通透。
- 华为 P9 分离不靠饱和：标准 saturation 1.02→1.0/contrast 1.05→1.04+separation 0.45，鲜艳 saturation 1.04→1.01/contrast 1.06→1.04+separation 0.7+midContrast 0.2——红绿蓝分离度与微对比撑德味张力，不无脑拉全局饱和，中性灰与暗部密度守住不与哈苏撞脸。
- 未动：.cube 本体、默认强度/颗粒/暗角分档、油润/原生硬旁路、gain map 守门、强度混合公式。自检：13 个 Swift 文件花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容）；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟。上传清单（与续批四十一至五十九合并去重）：FilmCamera/CameraTypes.swift、FilmFilterEngine.swift、TextureRefiner.swift + 根目录 CHANGELOG-detail.md。真机验：哈苏逆光人像脸颊不死白不发绿、诺基亚树影水面绿蓝有层次暗部不脏、5s 古早阴影不发黄、理光正片天空无色带、富士 NN 不蒙雾且与 CC 分得开、CN 近景人脸不红黄溢出、P9 鲜艳分离强但不廉价艳、哈苏标准与 P9 标准盲测分得开。

## 续批六十一（2026-12-28 预览克制档，未发）
- 预览强度衰减（CameraTypes LumenConstants 新增 previewStrengthFactor 0.8/previewAggressiveStrengthFactor 0.75/previewShadowChromaFloor 0.35 单源；FilmFilterEngine 新增 previewAggressiveStocks 理光正片/诺基亚浓郁）：processImpl 强度混合前 uiStrength 预览乘系数只做风格定调不吃成片满血，守护/影调分区量随 effectiveStrength 同步收；用户对比/饱和微调偏离量预览同乘 0.8。成片强度/微调原量不变，预览与成片差为合理收口（成片多解析力与终版量）。
- 预览颗粒/暗角复核全关（既有口径确认）：颗粒 grainAmount 预览恒 0、暗角/halation/漏光/质感/微反差均 !preview 门控，暗光取景不叠噪糊阴影；成片颗粒亮度门控+长边/1800 缩放、暗角只认 adj 不变。
- 防糊闸前置（FilmFilterEngine/TextureRefiner）：预览进 33^3 .cube 前高光软肩倍率 ×1.15（函数封顶 2.0，逆光灯牌不炸死白/发紫）；applyPreLUTColor 新增 previewShadowChroma 参数，预览全机型暗部去色度下限 0.35（max(机型表值,下限)，诺基亚表值 0.5/0.3 不被拉低），成片传 0 只认表值。中间缓冲 RGBAh 半浮点复核不变，软肩→LUT→混合不转 8-bit。
- 胶片预览去 HDR 提亮（CameraView）：hdrHighlightBoost 与扩展色域 layer/render colorspace 只留视频直通与原生/油润（originalMode，保 Fu 原生预览亮堂口径）；模拟相机胶片预览按 SDR sRGB 受控动态范围看准肤色/边缘，不用 gain map 逻辑二次拔高，成片落盘再走 gain map 守门。apply() 增 originalMode 翻转判定同步切 layer colorspace 防残留。
- 切档无残留（CameraView）：参数快照原子替换+paramsVersion 强制重绘既有机制复核（stock/adj/cubeLUT 同锁同快照，上一帧 adj 不串下一帧）；draw 检出 stock 变化时 clearPreviewMask 清光圈预览掩膜缓存。不做交叉淡化过渡（淡化本身即残影/糊）。
- 未动：.cube 本体、成片管线量、油润/原生硬旁路、默认强度/颗粒/暗角分档、gain map 守门。自检：13 个 Swift 文件花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容）；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传，等 Fu 说发再冒烟。上传清单（与续批四十一至六十合并去重）：FilmCamera/CameraTypes.swift、FilmFilterEngine.swift、TextureRefiner.swift、CameraView.swift + 根目录 CHANGELOG-detail.md。真机验：理光正片/富士 CN 取景红黄边缘不溢色成块、窗边灯牌亮部有过渡阴影有轮廓、预览与成片饱和差可接受且切档不掉帧无残影、原生/油润预览仍亮堂、胶片预览不再过艳糊成一坨。

## 续批六十二（2026-12-28 六点菜单闪退修复，未构建未上传）
- 崩溃定位（Fu 真机 1.0.3 崩溃日志 FilmCamera-2026-12-28-204335.ips）：EXC_BAD_ACCESS/SIGSEGV 栈保护区、主线程，129 帧中 37 帧 decodeMangledType + 30 帧 decodeGenericArgs 递归，入口 closure in ContentView.controlPanelContent → controlPanel → panelOverlays → mainScene → presentedView → body。不是业务递归/无限布局，是整棵 some View 泛型类型（面板内容+相机条+风格缩略图+质感+导入 LUT+详情各区全内联进一个 TupleView 类型）嵌套过深，首次打开六点面板实例化类型元数据时 Swift 运行时解码栈溢出。模拟器冒烟未打开面板故未暴露。
- 修复（CameraView.swift AnyView 类型擦除拆层，功能/动画/手势不变）：presentedView 擦除 mainScene、lifecycleView 擦除 presentedView；mainScene 内 topBar/preview/bottomControls 擦除；panelOverlays 内 topMenuPanel/filmDrawer/controlPanel/guideOverlay 擦除；controlPanel 两分支擦除 controlPanelContent；controlPanelContent 内 presetRow/controlPanelHeader/originalPanel/cameraStripSection/cameraDetailPanel/controlPanelBody 擦除；controlPanelBody 内 strengthRow/importedLUTSection、cameraDetailPanel 内四区+importedLUTSection、filmDrawer 内 header/content 擦除。每层泛型嵌套深度封顶，元数据解码不再递归爆栈。
- 未动：GlassComponents/AppState 缩略图逻辑（审计无递归，崩溃栈亦未指向）、面板内容与交互、玻璃 morph id（擦除在 morph 修饰符内侧，形变照常）。
- 自检：13 个 Swift 文件花括号全配平；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传，等 Fu 说发再云端冒烟。上传清单：FilmCamera/CameraView.swift + 根目录 CHANGELOG-detail.md。真机验：点六点菜单不闪退、原生/油润/胶片三预设切换、相机条/风格条滑动、上拉三级详情、下拉关闭、抽屉与顶栏菜单不闪退。

## 续批六十三（2026-12-28 官方拖动气泡恢复，未构建未上传）
- Fu 对照官方相机截图要求模式/变焦拖动气泡一致（续批四十七单一平滑块无气泡）。GlassComponents 新增 LiquidDragBubble：iOS 26 clear interactive 液态玻璃盖在文字上方，靠原生折射放大气泡下文字（不复制放大字层防重影/残影），无实色填充、无描边、无阴影；拖动横向椭圆拉伸+纵向微胀 1.07，弹簧 response 0.30/damping 0.82，松手回正。减弱透明度退半透明白填充（文字在气泡下仍可见），旧系统退 ultraThinMaterial。
- 模式胶囊（CameraView modeCapsule）：轨道改半透明实色（黑 0.22+白 0.08 细边）不套玻璃，气泡为唯一玻璃层防双高光/融合糊边；文字移气泡下（选中落日橙、未选白 0.9，轻阴影保可读），气泡宽 item/高 40、拖动横拉 1.08，拉伸后半宽 37.8<首档中心 39、纵胀 42.8<轨道 48，不越缘。变焦胶囊同构：气泡宽 item+4/高 40、横拉 1.16，半宽 26.7<首档中心 27。大字号 capsuleScale 时气泡宽公式封顶，拉伸后仍不越轨道缘。
- 手势/吸附/跨档震动/锁定拦截不变（气泡 allowsHitTesting false，高优先级拖动手势照常）；容器 liquidGlassContainer(spacing: 2) 同作用域。
- 自检：13 个 Swift 文件花括号全配平；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传（续批六十二构建中，勿叠跑）。上传清单：FilmCamera/CameraView.swift、GlassComponents.swift + 根目录 CHANGELOG-detail.md。真机验：模式/变焦拖动气泡放大折射、椭圆拉伸跟手、文字清晰无重影、气泡不越轨道无双高光、松手吸附回正、减弱透明度下文字可见。

## 续批六十四 · 版本说明精简

- App 内版本说明每版只留 3 条亮点，VERSION.md 同步精简；详细账仍在本文件。


## 续批六十五（2026-12-28 深夜真机三条）
1. 相册大图左右滑：父级分页改 simultaneousGesture+contentShape；页内拖动 including 掩码 scale>1.01 才参与（旧版回调 return 仍消费触摸）；放大清父级偏移；玻璃容器只包 chrome+信息卡；信息卡 Spacer 关命中；翻页阈值 0.22/0.35 屏宽。
2. 光圈等图标透面板：玻璃材质不吃 opacity，面板开时底部控件整棵移出层级（占位保布局），光圈/快门/六点/相册/模式气泡/翻转全不再透出。
3. 气泡拖动动效：显式 modeDragging/zoomDragging 状态；气泡内部 stretched 由 onChange 独立弹簧（0.35/0.62）驱动，不被跟手 disablesAnimations 事务掐断；拉伸加大（模式1.22/变焦1.32，纵1.18），气泡宽封顶同步防越缘。

## 续批六十六（2026-12-29 Live 播放两帧+照片说明精简，未构建未上传）
1. Live 两帧/卡顿三处修：环形 JPEG 编码从与音频/合成共用的 liveQueue 串行改专用并发队列双路编码（单帧慢不再整段被 busy 门控丢弃），完成按时间戳插入环形缓冲保序，质量 0.82→0.78；合成改均匀 30fps 时间轴（环形帧稀疏也按 1/30 网格取最近帧、重复帧复用已处理 pixelBuffer 不重算），writer 明示压缩参数（预期 30fps/关键帧 30/码率封顶）且未就绪等上限 1 秒→5 秒宁等不丢帧，颗粒/暗角/halation/漏光/水印只留静图不逐帧算（色彩/强度同参）；相册播放当前页预载 AVPlayer 停 0 秒（缓冲拉满、不等缓冲），长按即播，播放层改 AVPlayerLayer 直出无 VideoPlayer 控制条，停播回 0 秒保留预载、页面销毁才释放。
2. 照片说明只体现机型和滤镜：EXIF UserComment/TIFF ImageDescription 只写「机型 · 滤镜」（原生/油润只写名称），停写模式/像素/裁切/降级机器标记与「强度 N%」尾巴（CameraView/LiveCapture/EditView 三处写入源）；PhotoSaver.cleanPhotoDescription 单源清洗在 embeddingMetadata 与 Live 元数据入口兜底，继承的旧说明也清洗不透传；旧照片读回兼容剥标记/强度尾巴，信息卡标题只显机型·滤镜，captureMarker 仅内部兼容解析不再写入。

## 续批六十七（2026-12-29 滤镜强度抬回设计区，未构建未上传）
- 根因（审计量化）：管线/LUT 加载/旁路均正常，cube 本身非恒等；续批五十九默认 UI 0.46-0.64 经分段映射实际混合仅 0.42-0.59，预览再乘 0.8/0.75 只剩 0.34-0.44，暗光中性场景十三款两两差异均值 6.3/255、最近 0.9，必然「拍什么一个味」。外层锚点近恒等救不回。
- 默认强度分档抬回（CameraTypes 十三款 UI 0.78-0.92，实际约 0.66-0.72）：哈苏 HNCS 0.78/人像 0.80、富士 NN 0.80（低档保肤色高光）；华为标准 0.84、iPhone 5s 清透 0.84、理光负片 0.86、富士 CN 0.86、诺基亚自然 0.88、5s 古早 0.88、富士 CC 0.88、华为鲜艳 0.90、诺基亚浓郁 0.92、理光正片 0.92（高档）。导入 LUT/字段默认/adj 初始/sanitized 回退同步 0.85。强度映射公式与满格封顶 0.75 不动（一变量纪律，封顶 0.85 另议）。
- 预览系数（LumenConstants 单源）：previewStrengthFactor 0.8→0.95、previewAggressiveStrengthFactor 0.75→0.9（理光正片/诺基亚浓郁），用户对比/饱和微调预览同乘新系数；暗部去色度下限 0.35 与软肩 ×1.15 防糊闸保留。预览与成片只差一线，取景框可分辨。
- 近亲对开外层色相微调（只动 cube 路径生效字段 saturation/separation/warmMidHigh，不动 .cube；temperatureShift 在 cube 路径不生效故不用）：华为标准饱和 1.0→0.99（更中性德味）vs 鲜艳饱和 1.01→1.03+separation 0.7→0.78；哈苏 HNCS 饱和 1.0→0.99（更净）vs iPhone 5s 清透 warmMidHigh 0.3→0.45（中高亮更暖）；诺基亚自然（全表最弱）饱和 0.98→1.0+separation 0.25→0.38 青绿深蓝分离补量。
- 注释修正：defaultStrength 过期注释（旧写 ×0.65/默认 0.85-0.92 实际 0.55-0.60 与表不符）改与分段映射/新分档一致；FilmFilterEngine 预览系数、步骤 9 分档、gain map 告警注释同步——默认抬高后四告警款（哈苏 HNCS/理光正片/诺基亚浓/富士 NN）与重风格默认即降级 SDR 防 EDR 放大裁切/灰偏，用户拉低强度 <=0.58 自动恢复 HDR 补偿，强性格换稳定为既定取舍、真机盯哈苏高光与诺基亚灰偏是否显形。
- 自检：十三款默认脚本核对全在 0.78-0.92；13 个 Swift 文件花括号全配平；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传。上传清单（与续批六十五、六十六合并去重）：FilmCamera/CameraTypes.swift、FilmFilterEngine.swift（另六十五/六十六的 AlbumManager/CameraView/GlassComponents/CameraControl/LiveCapture/PhotoSaver/EditView/VideoRecorder）+ 根目录 CHANGELOG-detail.md。真机验：同多彩场景十三款连拍盲测可辨、暗光中性复拍差异可见、预览≈成片、哈苏逆光高光不死白、诺基亚暗部不脏灰、强款默认 SDR 无光晕。

## 续批六十八（2026-12-29 真机六条，未构建未上传）
1. 编辑底栏三段连块（GlassComponents/EditView）：根因 NativeEditTabBar spacing 0 且整页玻璃容器 spacing 8，相邻段必然融合。段间距改 12、整页容器融合距降 4，三段各自独立胶囊不再融合 blob；选中 morph 保留。
2. 编辑风格缩略图灰框（GlassComponents/AppState/EditView）：生成 key 补 LUT 身份（LUT 后到必重生成，旧版失败版被钉死）；单轮部分成功改合并+重试补齐不整表替换抹垫图；渲染后 extent 归一原点再取图、失败退底图 extent；垫图/显示兜底链加编辑预览原图→固定样片，永不灰格。
3. Live 只动两下（LiveCapture/AlbumManager）：环形帧长边 1280→960、JPEG 0.78→0.72、编码在飞 2→3 路提密度（与预览共用 CIContext 编码太慢是稀疏主因）；快照延后 1.55→1.8 秒等尾部帧入环；合成固定约 3 秒时间轴（按下±1.5 秒，首尾最近帧垫齐、中间取最近帧），时长不再随帧跨度缩水，日志记 sourceFrames/span；相册长按住播完循环、松手停，seek 完成才 play 防卡首帧。
4. 气泡静止折射过多（GlassComponents LiquidDragBubble）：静止 regular 弱折射，只有拖动切 clear interactive 放大折射；减弱透明度静止填充同步变淡。
5. 变焦气泡太圆（CameraView）：档宽 42→46、档间距 2→8（同底部导航段距观感）、气泡约 52×38 椭圆（不与模式气泡同长）、拖动横拉 1.32→1.18 封顶不越缘。
6. 六点胶片面板紧凑/展开（CameraView）：点开六点/切胶片先紧凑态，只到风格条「自定义」；上拖展开全部调节+相机详情同页滚动（导入 LUT 去重只出现一次），把手下拉收回紧凑、再下拉关闭；展开态页签/相机条不再淡化。
- 自检：13 个 Swift 文件花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容）；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传。上传清单：FilmCamera/AlbumManager.swift、AppState.swift、CameraView.swift、EditView.swift、GlassComponents.swift、LiveCapture.swift + 根目录 CHANGELOG-detail.md。真机验：编辑底栏三段分开、风格缩略图首开/切页回来不灰、Live 新拍长按约 3 秒流畅且按住循环、气泡静止文字清拖动才折射、变焦气泡椭圆档距分明、六点胶片紧凑到自定义上拖展开下拉收回。

## 续批六十九（2026-12-29 Live 亮预览/同滤镜/HDR/横拍转正，未构建未上传，六十八构建中）
1. Live 取景亮如视频（CameraView FilmPreviewView 新增 brightPreview，captureMode==.live 传入）：续批六十一胶片预览压 SDR 只留照片档，Live 档走 extended P3 layer + 高光掩膜 EDR 提亮（overall 0.18/highlight 0.85 同视频直通量），滤镜照常套不直通原帧；参数快照/Equatable/colorspace 切换全链同步 brightPreview，切档不残留。
2. Live 静图与片段同滤镜（LiveCapture synthesizeLiveClip）：颗粒/暗角不再逐帧清零、与静图同参烘入（颗粒种子固定 42 防逐帧闪烁），halation/漏光/水印/光圈仍只留静图；writer 写 709 色彩标记 + 每帧 pixelBuffer 附 709 primaries/transfer/matrix 附件（旧版无标记播放器默认矩阵解 HEVC 洗淡滤镜色，像只有第一帧有滤镜）；合成日志记 stock/strength/original/lut 可核。
3. Live 静图 HDR（CameraView saveCaptureDirectly）：静图取预览帧无系统 gain map，HDR 开时按处理后亮度合成高光 gain map（0.55 以下 0、高光渐入、1/4 分辨率）随 HEIF 写回，相册大图 allowedDynamicRange EDR 提亮；合成/编码失败回退 SDR HEIF 不丢图。片段仍 SDR HEVC（逐帧 HDR 近似不做，静图 HDR 为准）。
4. 相册 Live 播放流畅完整（AlbumManager）：当前页预载时 loadValuesAsynchronously 预解析 tracks/duration/playable，长按/循环重播 playImmediately(atRate:1) 不等缓冲策略；续批六十八固定 3 秒时间轴+按住循环保留。
5. 横拍转正（LiveCapture/CameraControl）：根源 Live 静图/环形帧取预览帧（连接恒 90° 竖屏），横握内容横置且从未转正（照片档靠 EXIF）。环形帧元组带拍摄角度（appendLiveRingFrame 传 queueCaptureRotationAngle），静图按下角度、片段逐帧按各自角度 uprightLiveFrame 补转（0°->EXIF8、180°->6、270°->3、90° 不转）；静图/片段画幅横拍宽高互换同照片档，不裁成竖图。
- 自检：13 个 Swift 文件花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容）；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传。上传清单：FilmCamera/CameraView.swift、LiveCapture.swift、CameraControl.swift、AlbumManager.swift + 根目录 CHANGELOG-detail.md。真机验：Live 取景与视频同亮且滤镜在、Live 长按片段全程同滤镜含颗粒暗角、静图 HDR 高光亮、相册长按即播流畅约 3 秒循环、横握拍 Live/照片相册正向横图。

## 续批七十（2026-12-29 顶栏官方化/菜单粘性弹出/底部同心圆，未构建未上传）
1. 顶栏官方化（CameraView topBar 及各顶栏按钮）：HDR/闪光/画幅/HEIF/防抖/常亮/视频格式/设置全部去掉液态玻璃轮廓与 morph 连体，只留图标/文字+轻阴影（亮取景可读），同官方相机；视觉字号收小（顶栏 19→17、图标 17→15、文字 13→12、视频格式宽 84→68），按钮间距 6→12，热区统一 44×44（格式 48×44）互不重叠，点击不再连在一起。橙色只留选中/激活态（HDR 开、闪光开/自动、防抖开、RAW、旋转构图、常亮开），未选白/灰。
2. 菜单粘性弹出（CameraView topMenuPanel/menuCard/formatPanelCard + GlassComponents menuDrop）：菜单卡去掉 morphID 不与按钮连体融合；卡片在顶栏下方 10pt 间隙处（padding top 60，顶栏底约 50）以顶边为锚 0.82→1 弹性展开，像从按钮下方区域粘出来，不从天上掉、不遮顶栏；横向锚点按按钮位置（左/中/右）不变，卡宽不变不压底部控件；收起反向缩回。下滑关闭/点外关闭/切换菜单逻辑不变。
3. 底部圆钮同心统一（CameraView shutterRow/modeRow）：光圈/六点/相册/翻转及占位统一 56×56 居中（旧 58/52 两档），图标在圆心；快门外框 80→76 与外环同径同心，内圆 64 居中，Live 橙圈同心。模式/变焦胶囊不变。
- 自检：13 个 Swift 文件花括号全配平；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传。上传清单：FilmCamera/CameraView.swift、GlassComponents.swift + 根目录 CHANGELOG-detail.md（与六十八/六十九合并去重）。真机验：顶栏无轮廓间距分明点按不串、菜单从按钮下方留隙粘性弹出不连体不遮挡、橙色只在激活态、底部四圆钮同大同心快门环居中。

## 续批七十一（2026-12-29 颗粒加重+胶片面板合并，未构建未上传）
1. 颗粒默认加重（CameraTypes 十三款表）：Fu 反馈加了颗粒不明显——旧默认 0.06-0.24 经颗粒核振幅（adj×0.9×0.22，中间调权重峰值）仅 ±2-6/255。富士/理光/5s 抬约 2.5-3 倍分档：5s 古早 0.06→0.30、清透 0.12→0.20（古早重于清透，旧表反了）；理光正片 0.16→0.38、负片 0.24→0.48（最重）；富士 CC 0.14→0.34、CN 0.18→0.42、NN 0.10→0.30（NN 最轻）。中间调约 ±5-12/255 可见不脏，极黑/纯白仍核内收至约 1/8；grainSize 联动 0.3+0.5×grain 随之略粗。干净机诺基亚 808/哈苏 X2D/华为 P9 与导入 LUT 仍 0 默认不启用；滑杆拉 0 即关、手动可开不变。颗粒仍只成片叠、预览不闪。
2. 胶片面板合并（CameraView，原一级全调节+上拖二级详情合一）：点击胶片紧凑态只有机型条+风格预览条（含「自定义」），面板按内容高收紧不再撑大框（紧凑 fixedSize，展开才外层滚动，去掉内层嵌套滚动）；上拖展开详细调节同页接在预览下方：模拟强度/质感/画质（无锐化开关）/画幅比例（4:3/3:2/1:1/16:9+前置横屏）/相机介绍/导入 LUT，画质与画幅并入此页。把手下拉收回紧凑、再下拉关闭不变。
3. 删「色彩配置」整段（cameraDetailPanel/colorConfigSection 删除）：与机型条+风格预览重复选风格、模拟强度重复一份，展开态风格预览条与强度各只剩一份；选风格统一走机型条+预览条。引导文案/注释同步（不再写三级详情）。
- 自检：13 个 Swift 文件花括号全配平；tools/check_luts.py exit 0，14 条既有警告同前；颗粒表脚本核对干净机全 0、富士/理光/5s 0.20-0.48；色彩配置 UI 文案零残留（仅注释说明已删）。本机无 swiftc，未构建未上传。上传清单：FilmCamera/CameraTypes.swift、CameraView.swift + 根目录 CHANGELOG-detail.md（与六十八/六十九/七十合并去重）。真机验：富士/理光/5s 新拍放大看颗粒可见、哈苏/诺基亚/华为无颗粒；点胶片只机型+预览小框、上拖展开强度/质感/画质/画幅/介绍/导入同页滚动、下拉收回，无色彩配置段、无重复预览条/强度。

## 续批七十二（2026-12-29 对焦太阳竖线+六点防误关+编辑滑杆小图实时，未构建未上传）
1. 对焦太阳照 Apple 原版（CameraView focusExposureSun）：删对焦框边斜连太阳的斜线，改框旁一条竖直细线（高 168pt），太阳落在线上、上下拖沿线调曝光（行程 ±72 始终在线上）、松手回中、双击归零不变；焦点贴右边缘时太阳与线翻到框左侧，不压框不出屏。
2. 六点面板防误关（CameraView controlPanel/把手）：删点面板外关闭（遮罩只压暗+拦背后取景点按）；关闭只走 X 按钮或明确下拉——isDeliberatePanelDismiss 判定纵向占主导（dy>dx×1.2）且慢拖过 110pt、或甩动实际过 64pt 且 predictedEnd 外推超实际 120pt，轻滑/横滑不关；面板本体与把手同判定，把手改 highPriorityGesture 保展开态滚动中也能下拉收回，展开态下拉只收回紧凑、再下拉才关闭；紧凑上拉展开加纵向占主导防横滑风格条误展开。
3. 编辑滑杆小图实时（EditView/GlassComponents）：拖动中（模拟强度/曝光/对比/饱和/halation/暗角/漏光/光圈/颗粒/质感强度/调色板全覆盖）渲染走宽封顶 720 的小图底图全管线后台算（约旧 1400 宽 1/4 像素，颗粒/暗角/halation 等效果照常实时可见，只降像素量），单飞+pending 合并、generation 防旧帧覆盖不变，滑杆本身不被渲染堵；松手切回 1400 宽补清晰帧（同参数也重渲染，lastRenderInteractive 档位判定防停在小图糊帧），放大看细节时拖动走 2600 清晰档保颗粒真实；首帧垫图改用小图底图；保存恒走全分辨率 baseImage 不受影响。TextureControlsView/PalettePadView 新增可选 onEditingChanged 回调，拍摄页不传行为不变。
- 自检：13 个 Swift 文件花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容）；tools/check_luts.py exit 0，14 条既有警告同前。本机无 swiftc，未构建未上传。上传清单：FilmCamera/CameraView.swift、EditView.swift、GlassComponents.swift + 根目录 CHANGELOG-detail.md（与六十八至七十一合并去重）。真机验：点按对焦太阳在线上竖直拖调曝光无斜线、贴右边缘对焦太阳翻左侧；六点轻滑/点外不关、明确下拉或 X 才关、展开态下拉先收回；编辑各滑杆拖动跟手实时变图、松手变清晰、保存成片全分辨率。

## 续批七十三（2026-12-29 真机十五条）
1. 编辑放大拖图范围（EditView EditZoomableImage）：手势改绑未缩放图框容器+裁切，放大后拖动只在图框内，框外按钮恢复可用。
2. 胶片自定义不展开大面板（CameraView）：调色板内嵌紧凑六点面板，取消恢复进入前值回小面板，完成保留回小面板；不再打开 640 高大抽屉。
3. 展开面板删相机介绍（CameraView）：图标/机型名/标签/文字整块删除，导入 LUT 上移到画幅下方。
4. 展开下拉收回灵敏化（CameraView）：收回与关闭拆阈值（收回 52/甩动 36，关闭仍 110/64 防误关），把手热区 18→30、过阈值即收回不等松手+闩锁防连关。
5. 气泡上下透字（GlassComponents/CameraView）：模式气泡高 40→36、变焦 38→34、纵向拉伸 1.18→1.10、玻璃下垫黑 0.10+细描边压鬼影。
6. Live 颗粒蒙层飘移（LiveCapture）：片段颗粒强度 0.4 倍、粒径收小、种子逐源帧变化、码率 8→12 倍像素，静图颗粒不变。
7. 相册 Live 只动两下真根因（AlbumManager）：LongPressGesture.onEnded 是识别成功非松手，播放 0.35 秒被自停；改 onLongPressGesture perform 开播、onPressingChanged 松手停，maximumDistance 50。
8. 质感三项叠加（CameraTypes/GlassComponents/TextureRefiner）：柔肤/光晕独立强度字段与颗粒叠加保留、数值不丢；选标准三项效果与数值全重置回刚拍原图；生效档同时亮起。
9. 滑杆小恢复图标（EditView/GlassComponents）：模拟强度/质感强度/光圈/曝光/对比/饱和/Halation/暗角/漏光数值旁小图标点按回默认，无玻璃胶囊不突兀。
10. 编辑底栏单胶囊（GlassComponents NativeEditTabBar）：288×48 一条轨道只留文字、气泡滑动（高 36），删图标与三段独立胶囊。
11. 相册删除确认贴垃圾桶（AlbumManager）：删底部 confirmationDialog，改垃圾桶下方 11pt 空隙锚定弹窗带箭头、明确取消、点外取消，不盖保存/编辑。
12. 按钮弹窗统一空隙（GlassComponents/CameraView）：顶栏菜单与按钮 11pt、menuDrop 去负偏移、遮罩硬边下移、光圈面板上移留隙。
13. 油润频率分离+亮度补偿（TextureRefiner/CameraControl）：曝光偏移 -0.3→-0.08EV、影调中间调微抬、守护降量防双重压高光；删微反差+整图模糊抵消，改高频衰减保留 0.62 的频率分离，预览成片同走。RAW 路线存 docs/oily-raw-roadmap.md 后续原型实验。
14. 相册编辑选滤镜预览不生效（EditView/GlassComponents）：原片/油润态 strength=0 未恢复是根因；选滤镜统一入口关原片、强度近零恢复机型默认、点已选同一款也回调生效。
15. 编辑整体卡顿（EditView/GlassComponents）：选滤镜两段渲染先 720 快帧后自动补 1400 清晰；缩略图底图改小图、生成降 utility 优先级、预览图变化不再重建整条缩略图。
- 上传清单：FilmCamera/AlbumManager.swift、AppState.swift、CameraControl.swift、CameraTypes.swift、CameraView.swift、EditView.swift、GlassComponents.swift、LiveCapture.swift、TextureRefiner.swift + CHANGELOG-detail.md + docs/oily-raw-roadmap.md。

## 续批七十四（2026-12-29 真机十二条，未构建未上传）
1. 预览/成片过曝（CameraView/TextureRefiner）：原生/油润/Live 预览 HDR 提亮统一降档（0.05/0.55→0/0.18、Live/raw 0.18/0.85→0.06/0.30），提亮前加高光软肩（0.75→0.72、1→0.92）；油润成片影调高光收口加强（0.75→0.72、1→0.94，中间调不动不回暗三成）；原生保持直通无成片处理。测光高光保护未接入（无现成直方图曝光闭环，低风险接入点不存在，留专项）。
2. 油润偏糊（TextureRefiner）：频率分离高频保留 0.62→0.75，半径系数 0.0016→0.0011。
3. 浅色选中勾（GlassComponents）：checkmark.circle.fill 改橙底白勾。
4. 二三级菜单拖小误关（CameraView）：收回时刻闩锁 0.8 秒内把手与面板双路 onEnded 均不得连带关闭，一次拖动只收一层。
5. 底部气泡透字（GlassComponents/CameraView）：气泡衬底 0.10→0.20，模式气泡高再收 4、变焦 34→30。
6. 相册 Live 松手循环+无声（AlbumManager）：加 DragGesture onEnded 松手兜底停播；播放前切 AVAudioSession playback/moviePlayback 并激活，player volume=1 非静音（MOV 音轨 LiveCapture 已写入 AAC）。
7. 质感选中规则（GlassComponents）：点击只切换查看不自动设默认强度，调整过才亮橙、拖回零取消、当前查看淡底、标准全清。
8. 编辑底栏透明（GlassComponents）：轨道改极淡填充，气泡衬底可调、编辑栏传 0.06 保透明液态玻璃，选中橙字。
9. 删除弹窗去箭头+浅色大图（AlbumManager）：删 triangle 箭头；大图背景改 appBackground 动态色浅色灰白/深色黑，弹窗 appPanel 动态色随之。
10. 顶栏弹窗下移（CameraView）：空隙 11→14（59→62）。
11. 相册保存/编辑按钮改小（AlbumManager）：headline→subheadline.bold，内边距收至与顶栏 40 高统一量级。
12. 编辑选滤镜预览不生效真根因（EditView）：scheduleRender 跳过条件 &&/|| 优先级错误致清晰帧后换 stock 被吞；加括号修正+点选 force 强制重绘（含已选同款）。
- 自检：13 Swift 花括号全配平；check_luts exit 0，14 条既有警告。未上传未打包。上传清单：FilmCamera/AlbumManager.swift、CameraView.swift、EditView.swift、GlassComponents.swift、TextureRefiner.swift + CHANGELOG-detail.md。

## 续批七十五（2026-12-29 界面收口，未测试未打包未上传）
1. 图标定版（Assets.xcassets/AppIcon.appiconset）：浅色暖米白/深色深黑几何落日 1024 满幅方角替换 AppIcon-1024/AppIcon-dark-1024，Contents.json 深色 luminosity 配置核对正确。
2. 按钮对称等比例（GlassComponents/CameraView/AlbumManager）：新增 ButtonSize 令牌（36 视觉/44 热区/44 底栏编辑/52 主操作上限，快门原生单独）；顶栏格式钮 48×44 收至 44×44 与同排等大；相册大图页三圆钮图标统一 16（原 16/17/16），视觉 40/热区 44 左右一致。审计确认：顶栏其余 44 等大、底栏四圆 56 对称、模式三档等宽、编辑取消/保存 68×38 对称标题居中、相册顶栏 38 对称——已合规不生硬改；视频格式 68 宽为文字必需保留。
3. 深浅配色+日落橙（GlassComponents）：sunset #FF8C3C 只用于选中/主操作/强调；新增 sunsetOnLight 压深版，编辑底栏选中字浅色用压深、深色用本色保对比。
4. 玻璃减噪防透字（GlassComponents）：LiquidDragBubble 衬底保留（批次74值不动）+ 上下边缘渐变压透字、中间透亮，白细高光 0.08→0.14；代码内无 AngularGradient 色散层可降；旧系统 tint 实心 0.22→0.14。iOS26 原生玻璃路径不动。
5. 手势收口（CameraView）：onDisappear 补清理 Live 长按任务/AE-AF 任务/快门与看原图残留（原只停水平仪+倒计时）。审计确认已合规不改：快门显式 PressReportingButtonStyle 覆盖根 TapPress、胶片抽屉下滑只绑抓手+顶栏、模式胶囊按下弹簧/拖动禁动画跟手/松手吸附切换、六点面板批次74闩锁不动。
6. 打包清理核实（project.pbxproj）：Resources 仅 Assets.xcassets+LUTs，refs/（约24.2MB）、tools/（约61KB）、根目录样张（约1.5MB）本就不在 App Target，未进安装包，本批无包体收益不夸大；仓库文件保留。LUTs 约12.6MB 为运行时必需不动。
7. 不加新功能、不恢复 4K120、不降画质、不改 LUT、不动批次74十二条逻辑。
- 自检：见交付报告。未测试未打包未上传，Fu 测批次74后有问题合并改。上传清单（待 Fu 指示）：FilmCamera/GlassComponents.swift、CameraView.swift、AlbumManager.swift、Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png、AppIcon-dark-1024.png + CHANGELOG-detail.md。

续批七十五合并（界面收口 + Fu 批次74验收反馈，2026-12-29，未测试未打包）：
1. 图标定版深浅两版、按钮对称审计、日落橙规范、玻璃减噪、手势收口（收口批）。
2. 油润高频保留 0.75→0.84、半径系数 0.0011→0.0009，边缘接近原生不过锐。
3. 相册多选勾圈：选中橙底白勾白边，未选中白底细边；导出按钮改“导出”，删除/导出等宽等高统一。
4. Live 原生逻辑：长按开始先震动、播一次不循环、播完/松手停回封面；音频会话预载即切 playback，播放时强制 unmute/volume=1/音轨启用并记 BootLog 诊断。
5. 气泡上下封边高衬底渐变、左右透感，文字层在气泡上方不透字不变形；编辑底栏气泡衬底归零选中橙字清晰；变焦胶囊放大一档（档宽46→52、轨道48→54、字14→15）。
6. 编辑滤镜预览根因：渲染中选滤镜记 pending，旧帧被 generation 丢弃后 pending 冲刷不带 force 被同参数跳过吞掉；现 pending 带 force 且清快照冲刷。

续批七十五追加（相册信息面板，2026-12-29，未测试未打包）：
1. 信息面板挤压保存/编辑（AlbumManager PhotoViewerView）：chrome 与信息卡由 Group 改 ZStack 叠层，玻璃容器不再纵向排布挤压；信息卡打开时保存/编辑淡出不可点（占位保留、位置固定底部），关闭恢复，toast 同步隐藏；顶栏返回/信息/删除/计数保持。
2. 信息面板顶部相机名截断（AlbumManager infoOverlay）：顶部不再显示相机/滤镜名，标题固定「照片信息」+ 关闭钮不截断不重叠；机型·滤镜移入下方「风格」行完整换行，设备行原有换行保留。
3. 面板透底花字（AlbumManager infoOverlay）：玻璃下加 appBackground 0.86 衬底（浅色灰白/深色黑），深浅模式文字都清晰，玻璃高光保留。

续批七十五追加（配色系统化统一，2026-12-29，未测试未打包未上传）：
1. 设计令牌 AppTheme（GlassComponents）：面板背板基色浅色暖灰白 #F7F4EE/深色深灰黑 #121214、弹窗背板统一浓度 0.86、大玻璃弱垫 0.10、描边浅黑雾 0.12/深白雾 0.16、主/次/弱文字三档、日落橙选中深色本色 #FF8C3C/浅色压深版、橙底黑字 onAccent、取景轨道背板/描边/字色、气泡封边、遮罩三档、玻璃阴影，全部一处定义。
2. 弹窗背板统一：照片信息面板（原 appBackground 0.86）、删除确认弹窗（原 appPanel 浅 0.88/深 0.72）、减弱透明度回退面（原 appBackground 0.96）改同一 AppTheme.panelBacking 同浓度；appPanel 定义对齐同值，编辑页渐变随之统一。抽屉/菜单/编辑面板大玻璃弱垫改同色系 panelBaseDark 0.10（保折射不盖死，浅色面仍 0 防发灰），恒深色面不靠 trait 解析防浅色外观垫变白。
3. 按钮/控件统一：选中段与主按钮橙底文字全改 onAccent（Glass/Camera/Album/Edit/AppState 共 20 处）、分段未选底/编辑轨道/HDR 标签改 fill 令牌、编辑轨道描边/删除弹窗描边/编辑分割线改 stroke 令牌、变焦模式轨道改 track 令牌、抽屉抓手改 fill 令牌、菜单/抽屉/引导遮罩改 scrim 令牌、气泡封边改 bubbleSeal 令牌（值不变）。
4. 未动：照片/滤镜/调色板内容色、红色删除与录制点、快门白环、勾圈橙底白勾、布局手势功能与批次74/75已修逻辑。深浅对比：浅背板配近黑字、深背板配白字、日落橙浅色压深版再压一档至对比 4.58:1、深色本色 8.08:1（令牌值核算）。
- 自检：13 Swift 花括号全配平（FilmFilterEngine 圆括号差为既有字符串内容）；AppTheme 引用 57 处分布 6 文件。未构建未上传，待 Fu 指示测试打包。上传清单：FilmCamera/GlassComponents.swift、CameraView.swift、AlbumManager.swift、EditView.swift、AppState.swift、FilmCameraApp.swift + CHANGELOG-detail.md（与批次75其余改动合并去重）。

续批七十五追加（Live 无声音根因，2026-12-29，未测试未打包未上传）：
1. 根因一（主）：ensureLiveAudioInput 只在麦克风已授权时挂输入+音频输出，进 Live 从不请求权限。续批二十删照片档 Live 死代码时连麦克风挂载/权限请求一并删除；未录过视频或重装后权限未定者，环形缓冲恒无音频样本，合成 MOV 无音轨，APP 内与导出系统相册都无声（最早原生 Live 有声音、现版无声与此吻合）。修：setLiveMode(true) 时 notDetermined 即 requestAccess，授权回来 prepareLiveAudio 独立事务补挂；denied/restricted 明示 toast「麦克风权限未开启，Live 无声」不静默。
2. 根因二：冷启动直进 Live 时 configure 只挂录制音频不挂 Live 麦克风，恒无声；改 queueLiveMode 时 ensureLiveAudioInput。
3. 根因三：相册播放把 AVAudioSession 切 .playback 后回 Live，采集会话已运行不自动切回，麦克风样本静音/不来；ensureLiveAudioInput 挂齐后显式切 playAndRecord/videoRecording 并激活。
4. 合成写入加固（LiveCapture）：音频 timing entries=1 时 duration 改整段 numSamples/采样率（旧版恒单样本时长，整段压成 1/48000 秒，AAC 可能丢弃）；视频/元数据 markAsFinished 移到音频 append 之后，排除 writer 交织不再接受音频；BootLog 记录 audioSource/audioAppended/audioSkipped，真机无声可定位是无样本还是没写进。
5. 导出配对 MOV 为同一合成文件（AlbumManager/PhotoSaver pairedVideo 原样透传），音轨写入后导出自动带声，不另转码。
- 自检：13 Swift 花括号配平。未构建未上传，待 Fu 指示。上传清单追加：FilmCamera/VideoRecorder.swift、CameraControl.swift、LiveCapture.swift + CHANGELOG-detail.md。
