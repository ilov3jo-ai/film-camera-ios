import SwiftUI
import AVFoundation
import CoreMotion
import CoreImage
import MetalKit
import UIKit
import UniformTypeIdentifiers
import ImageIO
import Photos
import CoreLocation

// 主取景界面（拆包：自 ContentView.swift 纯结构迁移，逻辑不变）

/// 拍摄页：按原生相机排布——顶栏小图标、全屏取景（网格/水平仪/变焦胶囊）、
/// 曝光补偿 / 大快门 / 六点面板、相册缩略图 / 模式胶囊 / 翻转。
/// Live 防抖在 Live 顶栏；纯视频顶栏只有常亮灯/格式/设置。
/// 所有面板/胶囊/弹窗统一液态玻璃，呼出走玻璃形变动画。
struct ContentView: View {
    @StateObject private var camera = CameraManager()
    /// 只持引用不订阅发布（订阅在 LevelOverlayHost），倾角更新不重算本页
    @State private var levelMonitor = LevelMonitor()
    @State private var stock: FilmStock = FilmStock.all[0]
    @State private var adj = FilmAdjustments()
    @State private var showAlbum = false
    @State private var toast: String?
    @State private var cubeCache: [String: CubeLUT] = [:]
    @State private var focusPoint: CGPoint?
    /// 对焦点成片归一化坐标（扣 aspect-fill 裁切后），
    /// 供预览/成片管线定位焦点用
    @State private var focusImagePoint: CGPoint?
    @State private var appeared = false
    /// 胶片抽屉（自定义调色板，风格条「自定义」呼出）
    @State private var showFilmDrawer = false
    /// 六点面板：胶片/质感（默认打开先看到胶片选项）
    @State private var showControlPanel = false
    /// 胶片紧凑态只有机型+预览，上拉展开详细调节（续批七十一）
    @State private var controlExpanded = false
    /// 胶片紧凑面板内嵌自定义调色板（续批七十三）：
    /// 不再打开大抽屉，取消/完成回紧凑小面板
    @State private var controlShowsPalette = false
    @State private var paletteBackup: (tone: Double, color: Double, intensity: Double)?
    /// 把手下拉收回闩锁：一次拖动只收回一次，不连关
    @State private var panelCollapseLatched = false
    /// 最近一次展开->紧凑收回时刻：同次拖动的 onEnded
    /// （把手+面板 simultaneous 双路）不得连带关闭
    @State private var panelCollapsedAt = Date.distantPast
    /// 顶栏二级菜单（一次只开一个，见 TopMenu）
    @State private var topMenu: TopMenu?
    /// 拍摄模式（视频=原始录制；照片=胶片；Live=防抖滤镜相机）
    @State private var captureMode: CaptureMode = .photo

    /// 任一菜单/面板打开：底部主界面控件整体隐藏，防透底重合（Fu 反馈）
    private var anyPanelOpen: Bool {
        showFilmDrawer || showControlPanel || topMenu != nil || showGuide
    }
    /// 画幅 / 网格 / 水平仪 / 曝光滑杆（点按对焦后短暂出现，原生式）
    /// 前置与后置同一套画幅（4:3/3:2/1:1/16:9 全开放可切）
    @State private var aspect: CaptureAspect = .ratio43
    /// 实际取景画幅：前置横构图模拟开启且前置时切 4:3 横构图布局
    /// （竖握拍横图，成片由相机层按横构图裁切，不再二次裁切）；
    /// 其余情况用所选画幅。
    private var effectiveAspectValue: CGFloat {
        if camera.frontLandscapeSim && camera.position == .front {
            return 4.0 / 3.0
        }
        return aspect.value
    }
    private var frontLandscapeActive: Bool {
        camera.frontLandscapeSim && camera.position == .front
    }
    // 设置持久化（设置页同 key 读写，改动即时生效）
    @AppStorage("setGrid") private var showGrid = true
    @AppStorage("setLevel") private var showLevel = true
    @AppStorage("setHistogram") private var showHistogram = false
    @AppStorage("setZebra") private var showZebra = false
    @AppStorage("setMirror") private var mirrorFront = true
    @AppStorage("setRetain") private var retainSettings = true
    @AppStorage("setRaw") private var preferRaw = false
    @AppStorage("setResolution") private var preferResolution = 24
    @AppStorage("setLiveStab") private var preferLiveStab = 0   // Live 防抖默认关
    @AppStorage("setHDR") private var preferHDR = true   // HDR 默认开（Fu 定版）
    @AppStorage("hdrDefaultOn101") private var hdrDefaultOn101 = false
    @AppStorage("setMarkStyle") private var preferMarkStyle = 0   // 水印/时间戳默认关闭
    @AppStorage("markDefaultOff103") private var markDefaultOff103 = false
    @AppStorage("setMarkPosition") private var preferMarkPosition = 0
    @AppStorage("setMarkText") private var preferMarkText = ""
    @AppStorage("setSound") private var shutterSound = true
    @AppStorage("hasSeenGuide") private var hasSeenGuide = false
    @State private var showSettings = false
    /// 样片对比浮层（六点面板「样片」按钮呼出，三预设对应）
    @State private var showSampleSheet = false
    @State private var showGuide = false
    @State private var guidePage = 0
    /// 只持引用不订阅发布（订阅在 HistogramOverlayHost）
    @State private var histogramStore = HistogramStore()
    @State private var toastToken = 0
    @State private var showAperture = false
    /// 对焦后曝光小太阳：框旁竖直细线+线上落日橙小太阳
    /// （Apple 原版式，续批七十二），上下拖动沿线调曝光
    @State private var showFocusExposure = false
    @State private var focusExposureToken = 0
    /// 小太阳拖动起点曝光值与跟手偏移（松手回中，曝光保留）
    @State private var focusExposureDragStart: Float?
    @State private var focusExposureSunOffset: CGFloat = 0
    /// 油润预设自动微降的曝光（-0.3）是否由预设写入：
    /// 切走时只还原自己写的那份，用户手调的曝光不动
    @State private var oilyDefaultEVApplied = false
    @State private var apertureHideToken = 0
    /// 上次排曝光条隐藏的时间（引用盒子，赋值不触发重渲染）：
    /// 横滑选档每帧都排一个 asyncAfter 是无谓的定时器堆积
    @State private var apertureHideBox = ApertureHideBox()
    /// 捏合变焦基准倍率
    @State private var pinchBaseZoom: CGFloat?
    /// 左下相册圆钮缩略图（最近拍/导入的一张）
    @State private var lastThumbnail: UIImage?
    /// 缩略图刷新令牌：删除/导入/编辑保存的通知刷新与拍摄直达
    /// 缩略图竞态时只认最新一次，旧结果不覆盖新图
    @State private var thumbnailToken = 0
    /// 风格抽屉：取景帧快照（生成缩略图）与自定义调色板开关
    @State private var drawerSnapshot: CIImage?
    @State private var drawerSnapshotToken = 0
    @State private var drawerShowsPalette = false
    /// 拍后/导入后进入编辑页
    @State private var editingCapture: CapturedPhoto?
    /// 用户导入的 .cube LUT 名（Documents/LUTs）
    @State private var importedLUTNames: [String] = []
    @State private var showLUTImporter = false
    /// 玻璃形变命名空间（按钮 <-> 面板液态形变）
    @Namespace private var glassNamespace
    /// 动态字体（续批五十）：无障碍大字号时胶囊档宽/高
    /// 同步放大，文字不截断不越轨；普通字号尺寸不变
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 前后台切换（续批五十五）：回前台校验会话真恢复、
    /// 刷新相册缩略图；进后台取消倒计时/长按等瞬态，
    /// 不留回前台后自动触发的拍摄
    @Environment(\.scenePhase) private var scenePhase
    private var capsuleScale: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 1.25 : 1
    }
    /// 可拖液态选择器（续批二十六）：拖动中 thumb 中心 x 与
    /// 最近档 index；nil=未拖，thumb 停在当前选中档
    @State private var zoomDragX: CGFloat?
    @State private var zoomDragging = false
    @State private var zoomDragIndex: Int?
    @State private var modeDragX: CGFloat?
    @State private var modeDragging = false
    @State private var modeDragIndex: Int?
    /// 按住看原图：取景长按期间预览直通原图，松手恢复模拟
    @State private var holdOriginal = false
    /// 定时拍摄：0=关 / 3 / 10 秒（顶栏按钮循环，视频模式不显示）
    @State private var timerSeconds = 0
    /// 倒计时剩余秒数（nil=未在倒计时）
    @State private var countdownRemaining: Int?
    @State private var countdownTask: Task<Void, Never>?
    /// 快门按下态（续批四十九）：touch down 内圆下沉+震动，
    /// 不等松手触发；AE/AF 长按锁定计时任务
    @State private var shutterPressed = false
    /// 省电闲置降频：45 秒无操作（调参/切档/对焦/面板）
    /// 预览降 30fps+720 宽，任一操作立即恢复 60/854；
    /// 成片管线不受影响。时刻存引用盒子，写入不触发重渲染
    @State private var idlePreview = false
    @State private var interactionBox = ApertureHideBox()
    @State private var aeAfLockTask: Task<Void, Never>?
    /// 收藏状态源（与风格条共用同一实例，星标一改相机条立即置顶刷新）
    @ObservedObject private var favorites = FavoriteStocksStore.shared
    /// 相机条已滚到的相机 id（与风格条 lastScrolledStockID 同理：
    /// 风格条选了别的相机时相机条跟随，本条点选先记 id 防重复滚）
    @State private var lastScrolledCameraID: String?

    /// 预览参数：锐化只作用成片，取景预览永不带锐化
    private var previewAdj: FilmAdjustments {
        var a = adj
        a.sharpeningEnabled = false
        // 光圈开时预览实时虚化（Vision 缓存掩膜低清近似，
        // 成片用真实深度）；关时恒 16 原生取景
        return a
    }

    private var cubeLUT: CubeLUT? {
        guard let name = stock.cubeName else { return nil }
        return cubeCache[name]
    }

    /// 面板呼出统一液态弹簧（玻璃形变/融合感）
    private var glassSpring: Animation { .panelSpring }

    var body: some View {
        cameraControlView
            // 全 App 点选按压反馈统一（选中态过渡见 Animation.tapSelect）
            .buttonStyle(TapPressButtonStyle())
            // 外观（跟随系统/浅色/深色）全 App 生效，设置页可改
            .appAppearance()
    }

    /// 相机控制键（iPhone 16 机身侧键，iOS 18+ 系统接口
    /// onCameraCaptureEvent）：按下即走与屏幕快门完全同一
    /// 套动作——照片拍、Live 拍 Live、视频开始/停止录制、
    /// 定时倒计时中按下取消。相册/设置/编辑/引导打开时
    /// 禁用，不在非取景界面误拍；相机未运行/切分辨率中
    /// 与屏幕快门同样的禁用条件。旧系统无此键直接透传。
    @ViewBuilder
    private var cameraControlView: some View {
        if #available(iOS 18.0, *) {
            observedView
                .onCameraCaptureEvent(
                    isEnabled: camera.state == .running
                        && !camera.isSwitchingResolution
                        && !showAlbum && !showSettings
                        && editingCapture == nil && !showGuide
                ) { event in
                    switch event.phase {
                    case .began:
                        // 按下即拍（官方相机手感），快门下沉
                        // 动效与震动同屏幕快门 touch down
                        shutterPressed = true
                        if captureMode == .live {
                            Haptics.livePress()
                        } else {
                            Haptics.impact(.medium)
                        }
                        fireShutter()
                    case .ended, .cancelled:
                        shutterPressed = false
                    @unknown default:
                        shutterPressed = false
                    }
                }
        } else {
            observedView
        }
    }

    /// 快门动作唯一入口：屏幕大快门与相机控制键共用，
    /// 模式分发/定时逻辑只此一份，不各写一套走偏。
    private func fireShutter() {
        if captureMode == .live {
            // 点按即拍 Live（Fu 定版）
            camera.captureLivePhoto()
        } else if captureMode == .video {
            camera.toggleRecording()
        } else if countdownRemaining != nil {
            // 倒计时中再点快门 = 取消定时
            cancelCountdown()
            showToast("定时已取消")
        } else if timerSeconds > 0 {
            startCountdown()
        } else {
            camera.capturePhoto()
        }
    }

    /// 修饰符链拆分（避免编译器类型检查超时）：每段不超过约 6 个修饰符。
    /// 观察层分四段串联：生命周期 -> 拍摄偏好同步 -> 成片/取景偏好同步 -> 相机状态回写。
    private var observedView: some View {
        cameraStateSyncView
    }

    /// 段 1：生命周期（出现/导入/直方图任务/消失）
    private var lifecycleView: some View {
        AnyView(presentedView)
            .onAppear { handleAppear() }
            .onChange(of: captureMode) { _, mode in
                noteInteraction()
                // 进 Live 先预热震动引擎，按下即震不被吞
                if mode == .live { Haptics.primeLive() }
            }
            .onChange(of: stock.id) { _, _ in
                adj.strength = stock.defaultStrength
                // 颗粒/暗角按机身底子默认（续批五十八）：
                // 干净机 0 不启用，胶片/街拍机按表开；
                // 之后滑杆可改可关（adj 拉到 0 即关）
                adj.applyStockDefaults(stock)
                camera.setLiveFilter(stock: stock, adj: adj, cubeLUT: cubeLUT)
                showToast("\(stock.cameraName) · \(stock.name)")
            }
            .task(id: showHistogram) { await histogramLoop() }
            .task { await idlePreviewLoop() }
            // adj 的 noteInteraction 并入段 2 的 adj onChange，
            // 滑杆拖动每步少一次整结构体 Equatable 比对
            .onChange(of: focusPoint) { _, _ in noteInteraction() }
            .onChange(of: anyPanelOpen) { _, _ in noteInteraction() }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    noteInteraction()
                    LocationTracker.shared.refresh()
                    camera.recoverSessionIfNeeded(reason: "foreground")
                    loadLatestAlbumThumbnail()
                case .background, .inactive:
                    // 后台停定位（缓存保留，5 分钟内仍可用）；
                    // 相机会话由系统中断，回前台 recover 复核
                    LocationTracker.shared.suspend()
                    cancelCountdown()
                    aeAfLockTask?.cancel(); aeAfLockTask = nil
                    shutterPressed = false
                    holdOriginal = false
                @unknown default:
                    break
                }
            }
            .onChange(of: camera.thermalState) { _, state in
                if state == .serious || state == .critical {
                    showToast("机身发热，已降低预览负载并放慢连拍")
                }
            }
            .onDisappear {
                levelMonitor.stop(); cancelCountdown()
                aeAfLockTask?.cancel(); aeAfLockTask = nil
                shutterPressed = false; holdOriginal = false
            }
    }

    /// 段 2：拍摄偏好 -> 相机（镜像/声音/Live/HDR/RAW/像素）
    private var capturePrefsSyncView: some View {
        lifecycleView
            .onChange(of: mirrorFront) { _, v in camera.setMirrorFront(v) }
            .onChange(of: shutterSound) { _, v in camera.shutterSound = v }
            .onChange(of: preferLiveStab) { _, v in
                if let level = LiveStabilizationLevel(rawValue: v) {
                    camera.setLiveStabilization(level)
                }
            }
            .onChange(of: preferHDR) { _, v in camera.hdrEnabled = v }
            .onChange(of: adj.originalMode) { _, v in
                camera.setOriginalMode(v, sharpeningEnabled: adj.sharpeningEnabled)
            }
            .onChange(of: adj.sharpeningEnabled) { _, v in
                camera.setOriginalMode(adj.originalMode, sharpeningEnabled: v)
            }
            .onChange(of: adj) { _, _ in
                noteInteraction()
                camera.setLiveFilter(stock: stock, adj: adj, cubeLUT: cubeLUT)
            }
            .onChange(of: cubeCache.count) { _, _ in
                camera.setLiveFilter(stock: stock, adj: adj, cubeLUT: cubeLUT)
            }
            .onChange(of: preferRaw) { _, v in
                if v && camera.state == .running && !camera.rawSupported {
                    preferRaw = false   // 不支持时开关回弹，不假装已开
                } else if v != camera.rawEnabled { camera.setRawEnabled(v) }
            }
            .onChange(of: preferResolution) { _, v in
                if let target = PhotoResolution(rawValue: v) { camera.setResolution(target) }
            }
    }

    /// 段 3：日期戳/水印/水平仪偏好同步（视频无防抖偏好）
    private var outputPrefsSyncView: some View {
        capturePrefsSyncView
            .onChange(of: adj.markStyle) { _, v in preferMarkStyle = Self.markStyleCode(v) }
            .onChange(of: adj.markPosition) { _, v in preferMarkPosition = Self.markPositionCode(v) }
            .onChange(of: adj.customDateText) { _, v in preferMarkText = v }
            .onChange(of: showLevel) { _, v in
                if v { levelMonitor.start() } else { levelMonitor.stop() }
            }
    }

    /// 段 4：相机实际状态 -> 偏好回写（顶栏/设置页保持一致）
    private var cameraStateSyncView: some View {
        outputPrefsSyncView
            .onChange(of: camera.rawEnabled) { _, v in if preferRaw != v { preferRaw = v } }
            .onChange(of: camera.resolution) { _, v in preferResolution = v.rawValue }
            .onChange(of: camera.liveStabilization) { _, v in
                preferLiveStab = v.rawValue
            }
            .onChange(of: camera.hdrEnabled) { _, v in preferHDR = v }
            .onChange(of: camera.oilyDarkHint) { _, hint in
                // 油润暗光保底建议（续批五十）：只提示不自动
                // 切档，像素档是用户选择；进入暗光只弹一次
                if hint {
                    showToast("暗光 ISO \(Int(camera.currentISO))，油润\(camera.resolution.label)易粗噪，建议切\(camera.resolution == .mp48 ? "24MP" : "12MP")")
                }
            }
            .onChange(of: camera.liveStabilizationUnavailable) { _, unavailable in
                // 防抖变不可用时菜单正开着就一并收起，
                // 不留一个无入口的悬空菜单（纯视频无防抖菜单）
                if unavailable && captureMode == .live
                    && topMenu == .stabilization {
                    withAnimation(glassSpring) { topMenu = nil }
                }
            }
            .onChange(of: showAlbum) { _, open in
                // 横屏相册：进相册解锁横屏（网格/大图/Live
                // 跟随旋转），关相册锁回竖屏取景并转回
                OrientationLock.set(open ? .allButUpsideDown
                                         : .portrait)
                if !open { loadLatestAlbumThumbnail() }
            }
            // 相册内删除/导入/编辑保存即时刷新左下缩略图，
            // 不等相册关闭（删掉最新一张后圆钮不再留旧图）
            .onReceive(NotificationCenter.default.publisher(
                for: .albumContentsChanged)) { _ in
                loadLatestAlbumThumbnail()
            }
            .onChange(of: editingCapture?.id) { _, newID in
                if newID == nil { loadLatestAlbumThumbnail() }
            }
    }

    /// 修饰符链拆分：呈现层（sheet / 全屏编辑）
    private var presentedView: some View {
        // 续批六十二：AnyView 类型擦除拆层。1.0.3 六点面板闪退
        // 崩溃日志为 EXC_BAD_ACCESS 栈保护、主线程 67 帧
        // decodeMangledType/decodeGenericArgs 递归——不是业务递归，
        // 是整棵 some View 泛型类型嵌套过深，首次打开面板实例化
        // 类型元数据时解码栈溢出。主场景/面板/面板子区一律擦除
        // 为 AnyView 断开泛型嵌套，功能与动画不变。
        AnyView(mainScene)
        .fullScreenCover(isPresented: $showAlbum) {
            AlbumView(cubeCache: cubeCache, stock: stock, adj: adj)
                .pageEntrance()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(adj: $adj, onRewatchGuide: {
                withAnimation(.pageSpring) { showSettings = false }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    guidePage = 0
                    withAnimation(glassSpring) { showGuide = true }
                }
            }, onClearCache: { lastThumbnail = nil })
            .pageEntrance(distance: 8)
            .presentationCornerRadius(GlassRadius.large)
        }
        .fullScreenCover(item: $editingCapture) { capture in
            EditView(capture: capture, cubeCache: cubeCache, stock: stock, adj: adj)
                .pageEntrance()
        }
        .sheet(isPresented: $showSampleSheet) {
            // 传 stock 绑定：浮层内切相机/风格样片跟随，选风格回写拍摄页；
            // 打开即对应当前预设（原生/油润/胶片），页内可切预览
            CameraSampleSheet(stock: $stock, adj: adj, cubeCache: cubeCache)
                .pageEntrance(distance: 8)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(GlassRadius.large)
        }
        .fileImporter(isPresented: $showLUTImporter,
                      allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data],
                      allowsMultipleSelection: false) { result in
            handleLUTImport(result)
        }
    }

    /// 主场景（取景 + 面板 + 提示），独立子视图便于类型检查
    private var mainScene: some View {
        // 大玻璃容器（续批二十四）：spacing=6 小融合距离，
        // 只有相邻/同 id 形变（顶栏按钮->菜单卡、六点->
        // 面板、选中模式/变焦）才融合，远距离玻璃互不拉扯；
        // 快门本体不套玻璃外圈不变形。拍摄面恒深色 scheme。
        ZStack {
                Color.appBackground.ignoresSafeArea()
                // 极淡光晕给底部玻璃一点折射底色，不抢取景
                // 径向渐变代替 blur：同等柔光晕，不走离屏模糊通道
                // （取景 60fps 下每帧合成省一次大半径 blur）
                Circle().fill(RadialGradient(
                    colors: [Color.sunset.opacity(0.10), .clear],
                    center: .center, startRadius: 0, endRadius: 160))
                    .frame(width: 320, height: 320)
                    .offset(x: -150, y: 380)
                    .allowsHitTesting(false)

                GeometryReader { geo in
                    VStack(spacing: 0) {
                        // 层级淡化：一级菜单（顶栏/底部）被二级面板压住时淡化
                        AnyView(topBar)
                            .opacity(showFilmDrawer || showControlPanel || showGuide ? 0.3 : 1)
                            // 淡化动画只挂顶栏自身，不挂整个
                            // VStack——旧版整棵动画会连带取景
                            // 预览逐帧重布局，弹窗升起掉帧
                            .animation(glassSpring,
                                       value: showFilmDrawer
                                           || showControlPanel
                                           || showGuide)
                            .allowsHitTesting(!(showFilmDrawer || showControlPanel || showGuide))
                        AnyView(preview(width: geo.size.width,
                                height: max(240, geo.size.height - 58 - 156)))
                        // 面板开时底部控件整棵移出层级（续批六十五）：
                        // 玻璃材质不吃 opacity，旧版只设透明度 0，
                        // 光圈/快门/翻转/气泡仍透过面板显示
                        if anyPanelOpen {
                            Color.clear.frame(height: 128)
                        } else {
                            AnyView(bottomControls)
                        }
                    }
                }

                // 显隐动画作用域只收在浮层子树：旧版挂根
                // 视图时弹窗一开，取景/顶栏/底栏的布局与
                // 透明度变化全被同一弹簧逐帧动画，掉帧源
                panelOverlays
                    .animation(glassSpring, value: topMenu)
                    .animation(glassSpring, value: showFilmDrawer)
                    .animation(glassSpring, value: showControlPanel)
                    .animation(glassSpring, value: showGuide)
                // 浮层层级审计：面板 5/6、顶栏菜单 7、引导 10；
                // 倒计时/提示/错误条恒在面板之上不被压住（8/9）
                countdownOverlay.zIndex(8)
                toastOverlay.zIndex(9)
                    .animation(glassSpring, value: toast)
                errorBanner.zIndex(9)
                    .animation(glassSpring, value: camera.errorMessage)
        }
        // 续批四十八：触发钮（顶栏/六点）与二级菜单/抽屉/面板
        // 同一 GlassEffectContainer 作用域，morph 融合不断；
        // 取景/快门/缩略图不套 glassEffect，容器不给它们加玻璃。
        // 内层变焦/模式胶囊自有容器为其子作用域（单滑块融合）。
        .liquidGlassContainer(spacing: 8)
        // 面板/菜单显隐弹簧作用域已收进浮层子树（见
        // panelOverlays），根视图不再挂全场景动画；
        // 各开关入口本就包 withAnimation(glassSpring)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var panelOverlays: some View {
        if let topMenu {
            // 过渡只留卡片自身一层（topMenuPanel 内）：
            // 旧版外层整屏 ZStack 再叠一层 menuDrop，
            // 缩放/透明度双倍叠加（0.88^2），动效发闷
            AnyView(topMenuPanel(topMenu))
                .zIndex(7)
        }

        if showFilmDrawer {
            AnyView(filmDrawer)
                .transition(.panelRise)
                .zIndex(5)
        }

        if showControlPanel {
            AnyView(controlPanel)
                .transition(.panelRise)
                .zIndex(6)
        }

        if showGuide {
            AnyView(guideOverlay)
                .transition(.fadeScale)
                .zIndex(10)
        }
    }

    @ViewBuilder private var toastOverlay: some View {
        if let toast {
            VStack {
                Text(toast)
                    .font(.footnote).foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .liquidGlass(cornerRadius: 999, clearGlass: true)
                    .padding(.horizontal, 24)
                    .padding(.top, 64)
                Spacer()
            }
            .transition(.offset(y: -18).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var errorBanner: some View {
        if let message = camera.errorMessage {
            VStack {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.sunset)
                    Text(message).font(.footnote).foregroundStyle(Color.appPrimaryText)
                    Button {
                        withAnimation(glassSpring) { camera.errorMessage = nil }
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.gray)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .liquidGlass(cornerRadius: GlassRadius.small, clearGlass: true)
                .padding(.horizontal, 20).padding(.top, 70)
                Spacer()
            }
            .transition(.offset(y: -18).combined(with: .opacity))
        }
    }

    /// 预热全部风格缩略图（固定样片底图，重复调用只补缺失）
    private func prewarmStyleThumbnails() {
        guard let fixed = FixedSample.primary else { return }
        StyleThumbnailCache.shared.prewarm(
            baseImage: fixed, adj: adj, cubeCache: cubeCache)
    }

    private func handleAppear() {
        guard !appeared else { return }
        appeared = true
        BootLog.write("ContentView onAppear, first frame rendered")
        // 1.0.1 起 HDR 默认开：老安装存的关状态一次性拉回开，之后尊重用户选择
        if !hdrDefaultOn101 {
            hdrDefaultOn101 = true
            preferHDR = true
            camera.hdrEnabled = true
        }
        applyPersistedSettings()
        retryPendingSaves()   // 上次保存失败暂存的成片自动恢复入册
        camera.captureAspect = aspect.value
        loadLatestAlbumThumbnail()
        camera.onCapture = { capture in
            Haptics.impact(.medium)
            updateThumbnail(from: capture)
            saveCaptureDirectly(capture)   // 拍完直接保存，不跳编辑页（Fu 反馈）
        }
        camera.onResolutionMessage = { message in showToast(message) }
        camera.onStabilizationMessage = { message in showToast(message) }
        camera.onVideoMessage = { message in showToast(message) }
        // 首帧只渲染 UI；相机/水平仪/LUT 全部延迟异步初始化，失败走错误界面不崩
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            BootLog.write("deferred camera.start")
            camera.start()
            if showLevel { levelMonitor.start() }
            if !hasSeenGuide {
                guidePage = 0
                withAnimation(glassSpring) { showGuide = true }
            }
        }
        // 风格缩略图预缓存：出现即后台预生成全部风格（不等相机），
        // LUT 加载完再补一轮，打开抽屉/六点菜单直接取缓存；
        // 首次打开若还没齐，缩略图条任务会重试补齐（见生成逻辑）
        prewarmStyleThumbnails()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            prewarmStyleThumbnails()
        }
        DispatchQueue.global(qos: .utility).async {
            var loaded: [String: CubeLUT] = [:]
            var missingBuiltin: [String] = []
            for item in FilmStock.all {
                guard let name = item.cubeName else { continue }
                if let lut = CubeLUT.load(named: name) {
                    loaded[name] = lut
                } else if !missingBuiltin.contains(name) {
                    // 内置 LUT 缺失/损坏：该风格自动退原图
                    // （不黑图不崩），但必须明示不静默装没事
                    missingBuiltin.append(name)
                }
            }
            // 用户导入的 LUT（Documents/LUTs）一并加载
            var imported: [String] = []
            if let docs = FileManager.default.urls(
                for: .documentDirectory, in: .userDomainMask).first {
                let dir = docs.appendingPathComponent("LUTs")
                let files = (try? FileManager.default.contentsOfDirectory(
                    at: dir, includingPropertiesForKeys: nil)) ?? []
                for url in files where url.pathExtension.lowercased() == "cube" {
                    let name = url.deletingPathExtension().lastPathComponent
                    if let lut = CubeLUT.parse(url: url) {
                        loaded[name] = lut
                        imported.append(name)
                    }
                }
            }
            BootLog.write("LUT load done: \(loaded.count) missingBuiltin=\(missingBuiltin)")
            DispatchQueue.main.async {
                cubeCache = loaded
                importedLUTNames = imported.sorted()
                if !missingBuiltin.isEmpty {
                    showToast("部分滤镜文件缺失，已用原图")
                }
                // LUT 到齐后立刻预热带 LUT 的缩略图，
                // 不等用户第一次打开面板才现算
                prewarmStyleThumbnails()
            }
        }
    }

    private static func markStyleCode(_ style: MarkStyle) -> Int {
        switch style {
        case .off: return 0
        case .watermark: return 1
        case .date: return 2
        case .both: return 3
        }
    }
    private static func markStyle(fromCode code: Int) -> MarkStyle {
        switch code {
        case 0: return .off
        case 1: return .watermark
        case 3: return .both
        default: return .date
        }
    }
    private static func markPositionCode(_ position: MarkPosition) -> Int {
        switch position {
        case .bottomRight: return 0
        case .bottomLeft: return 1
        case .topRight: return 2
        case .topLeft: return 3
        }
    }
    private static func markPosition(fromCode code: Int) -> MarkPosition {
        switch code {
        case 1: return .bottomLeft
        case 2: return .topRight
        case 3: return .topLeft
        default: return .bottomRight
        }
    }

    /// 左下相册圆钮缩略图：取 APP 内相册最新一张；相册空了
    /// （如删光）必须清掉旧图回占位图标，旧版 guard 直接
    /// return 会把已删照片留在圆钮上（Fu 反馈）。
    private func loadLatestAlbumThumbnail() {
        thumbnailToken += 1
        let token = thumbnailToken
        DispatchQueue.global(qos: .utility).async {
            let imageExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "png"]
            let latest = PhotoSaver.AppAlbum.listItems()
                .first(where: { imageExtensions.contains($0.pathExtension.lowercased()) })
            let thumb = latest.flatMap {
                ExportImageNormalizer.downsampledImage(url: $0, maxPixelSize: 240)
            }
            DispatchQueue.main.async {
                guard thumbnailToken == token else { return }
                lastThumbnail = thumb
            }
        }
    }

    /// 保留设置开：恢复上次格式/像素/Live 防抖/HDR/镜像/声音/水印日期；
    /// 关：每次启动回到默认（原生「保留设置」行为）
    private func applyPersistedSettings() {
        // 1.0.3：水印/时间戳改默认关闭，老用户存的日期戳一次性清掉，
        // 之后在设置里自己开的照常保留
        if !markDefaultOff103 {
            preferMarkStyle = 0
            markDefaultOff103 = true
        }
        if !retainSettings {
            preferRaw = false; preferResolution = 24; preferLiveStab = 0
            preferHDR = true; preferMarkStyle = 0
            preferMarkPosition = 0; preferMarkText = ""
            showGrid = true; showLevel = true
            showHistogram = false; showZebra = false
        }
        camera.rawEnabled = preferRaw
        camera.resolution = PhotoResolution(rawValue: preferResolution) ?? .mp24
        camera.displayResolution = camera.resolution
        camera.liveStabilization = LiveStabilizationLevel(rawValue: preferLiveStab) ?? .off
        camera.hdrEnabled = preferHDR
        camera.mirrorFront = mirrorFront
        camera.shutterSound = shutterSound
        adj.markStyle = Self.markStyle(fromCode: preferMarkStyle)
        adj.markPosition = Self.markPosition(fromCode: preferMarkPosition)
        adj.customDateText = preferMarkText
        camera.setOriginalMode(adj.originalMode,
                               sharpeningEnabled: adj.sharpeningEnabled)
        camera.apertureValue = adj.aperture
    }

    /// 直方图小窗数据：开启时每 0.7 秒用取景帧快照后台算 RGB 分布
    /// 记一次操作并退出闲置降频（主线程调用）
    private func noteInteraction() {
        interactionBox.lastScheduledAt =
            Date().timeIntervalSince1970
        if idlePreview { idlePreview = false }
    }

    /// 闲置巡检：5 秒一查，录制/倒计时/面板打开时不降
    private func idlePreviewLoop() async {
        interactionBox.lastScheduledAt =
            Date().timeIntervalSince1970
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            let idleFor = Date().timeIntervalSince1970
                - interactionBox.lastScheduledAt
            let shouldIdle = idleFor > 45
                && captureMode != .video
                && !camera.isRecording
                && countdownRemaining == nil
                && !anyPanelOpen && !showAperture
            if shouldIdle != idlePreview {
                idlePreview = shouldIdle
            }
        }
    }

    private func histogramLoop() async {
        while showHistogram && !Task.isCancelled {
            if camera.state == .running {
                // 快照渲染（480px createCGImage）也放后台：
                // 旧版在主线程取快照，每 0.7 秒卡一小下；
                // snapshotFrame 自带锁保护，可任意线程调
                let cam = camera
                let histogram: HistogramData = await Task.detached(priority: .utility) {
                    guard let frame = cam.snapshotFrame(),
                          frame.extent.width > 0,
                          frame.extent.height > 0 else { return HistogramData() }
                    // 明确渲染为 RGBA8，避免依赖 CGImage 的通道排列猜 R/G/B。
                    let width = 96
                    let height = max(1, Int((CGFloat(width)
                        * frame.extent.height / frame.extent.width).rounded()))
                    let image = frame
                        .transformed(by: CGAffineTransform(
                            translationX: -frame.extent.origin.x,
                            y: -frame.extent.origin.y))
                        .transformed(by: CGAffineTransform(
                            scaleX: CGFloat(width) / frame.extent.width,
                            y: CGFloat(height) / frame.extent.height))
                    var pixels = [UInt8](repeating: 0,
                                         count: width * height * 4)
                    FilmProcessor.shared.context.render(
                        image, toBitmap: &pixels, rowBytes: width * 4,
                        bounds: CGRect(x: 0, y: 0,
                                       width: width, height: height),
                        format: .RGBA8,
                        colorSpace: FilmProcessor.sRGBSpace)

                    var red = [Double](repeating: 0, count: 32)
                    var green = [Double](repeating: 0, count: 32)
                    var blue = [Double](repeating: 0, count: 32)
                    for i in stride(from: 0, to: pixels.count, by: 4) {
                        red[min(31, Int(pixels[i]) * 32 / 256)] += 1
                        green[min(31, Int(pixels[i + 1]) * 32 / 256)] += 1
                        blue[min(31, Int(pixels[i + 2]) * 32 / 256)] += 1
                    }
                    // 三通道共用峰值：保留通道间相对强弱。
                    let peak = max(red.max() ?? 0,
                                   green.max() ?? 0,
                                   blue.max() ?? 0, 1)
                    return HistogramData(
                        red: red.map { $0 / peak },
                        green: green.map { $0 / peak },
                        blue: blue.map { $0 / peak })
                }.value
                // 变化不明显就不发布：发布只重绘直方图小窗
                // （HistogramOverlayHost 隔离订阅），静态场景免重渲染
                if !histogram.isEmpty,
                   histogram.differs(from: histogramStore.data) {
                    histogramStore.data = histogram
                }
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
    }

    private var histogramOverlay: some View {
        HistogramOverlayHost(store: histogramStore)
    }

    /// 新手引导：首次打开出现，可跳过，只出现一次（设置页可重看）
    private var guideOverlay: some View {
        let pages: [(String, String, String)] = [
            ("camera.aperture", "光圈与风格", "点快门左侧光圈钮调 ƒ 值景深虚化（双击关闭）；点右下六点选模拟相机，横滑缩略图换风格"),
            ("circle.grid.3x3.fill", "六点选相机和质感", "点右下六点选原生/油润/胶片预设与模拟相机，上拉展开详细调节"),
            ("doc.on.doc", "RAW 双存", "顶栏 HEIF 胶囊切普通/RAW 与 12/24/48MP；RAW 存模拟成片 + 原片两张"),
            ("gearshape", "设置", "顶栏齿轮里有网格、水平仪、直方图、斑马纹、镜像前置等，都会记住"),
        ]
        return ZStack(alignment: .center) {
            AppTheme.scrimStrong.ignoresSafeArea()
            VStack(spacing: 18) {
                HStack {
                    Spacer()
                    Button("跳过") { finishGuide() }
                        .font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText.opacity(0.8))
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                        .contentShape(Capsule())
                }
                Image(systemName: pages[guidePage].0)
                    .font(.system(size: AppIcon.large, weight: .medium))
                    .foregroundStyle(Color.sunset)
                    .frame(height: 48)
                Text(pages[guidePage].1).font(.title3.bold()).foregroundStyle(Color.appPrimaryText)
                    .id("guideTitle-\(guidePage)")
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                Text(pages[guidePage].2)
                    .font(.subheadline).foregroundStyle(Color.appPrimaryText.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 66)
                    .id("guideBody-\(guidePage)")
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                HStack(spacing: 6) {
                    ForEach(0..<pages.count, id: \.self) { i in
                        Circle().fill(i == guidePage ? Color.sunset : .white.opacity(0.3))
                            .frame(width: 7, height: 7)
                            .scaleEffect(i == guidePage ? 1.3 : 1)
                    }
                }
                .animation(glassSpring, value: guidePage)
                Button {
                    if guidePage < pages.count - 1 {
                        withAnimation(glassSpring) { guidePage += 1 }
                    } else { finishGuide() }
                } label: {
                    Text(guidePage < pages.count - 1 ? "下一步" : "开始拍摄")
                        .font(.headline).foregroundStyle(AppTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        // 实色主按钮 + 全胶囊热区（续批四十：
                        // 玻璃 tint 套玻璃卡 + 整卡下滑手势
                        // 时确认键真机点不动）
                        .background(Color.sunset, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(24)
            .liquidGlassSurface(cornerRadius: GlassRadius.large)
            .padding(.horizontal, 28)
            // 引导卡垂直居中；整卡不再挂下滑手势抢按钮
            // 单点（续批四十），关闭只走跳过/开始拍摄
        }
    }

    private func finishGuide() {
        hasSeenGuide = true
        withAnimation(glassSpring) { showGuide = false }
    }

    /// 最近一张缩略图（后台降采样渲染，不卡 UI）
    private func updateThumbnail(from capture: CapturedPhoto) {
        thumbnailToken += 1
        let token = thumbnailToken
        // 拍照提速：优先取原文件内嵌缩略图（ImageIO 硬解
        // 小图），不再拿全尺寸 orientedImage 走 CIContext
        // 与成片滤镜/编码抢 GPU；无内嵌图才回退旧渲染路。
        // 缩略图本就是未套滤镜的原图口径，两路一致。
        if let data = capture.originalData {
            DispatchQueue.global(qos: .userInitiated).async {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 320,
                    kCGImageSourceShouldCacheImmediately: true,
                ]
                if let source = CGImageSourceCreateWithData(
                        data as CFData, nil),
                   let cg = CGImageSourceCreateThumbnailAtIndex(
                        source, 0, options as CFDictionary) {
                    let ui = UIImage(cgImage: cg)
                    DispatchQueue.main.async {
                        guard thumbnailToken == token else { return }
                        lastThumbnail = ui
                    }
                    return
                }
                renderThumbnailFallback(capture.orientedImage,
                                        token: token)
            }
            return
        }
        renderThumbnailFallback(capture.orientedImage, token: token)
    }

    private func renderThumbnailFallback(_ image: CIImage,
                                         token: Int) {
        // 续批四十九：缩略图不等落盘、userInitiated 立即出，
        // 保存管线在后台 detached 队列不阻塞下一张
        DispatchQueue.global(qos: .userInitiated).async {
            var thumb = image
            let extent = thumb.extent
            guard extent.width > 0, extent.height > 0,
                  extent.width.isFinite, extent.height.isFinite else { return }
            let side = min(extent.width, extent.height)
            thumb = thumb.cropped(to: CGRect(x: extent.midX - side / 2,
                                             y: extent.midY - side / 2,
                                             width: side, height: side))
            if side > 160 {
                let scale = 160 / side
                thumb = thumb.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
            guard let cg = FilmProcessor.shared.context.createCGImage(
                thumb, from: thumb.extent) else { return }
            let ui = UIImage(cgImage: cg)
            DispatchQueue.main.async {
                guard thumbnailToken == token else { return }
                lastThumbnail = ui
            }
        }
    }

    /// 拍完直接保存：套当前模拟（原片直通）中心裁画幅后先存 APP 内
    /// 相册（RAW/Live 一并），不自动进系统相册；用户在相册查看页点
    /// 「保存到系统相册」才导出。编辑改到相册里点图再进。
    /// 保存失败恢复：后台重试暂存成片，恢复了才提示，
    /// 无暂存/仍失败静默（下轮启动或下次保存成功再试）
    private func retryPendingSaves() {
        Task.detached(priority: .utility) {
            let result = SaveRecovery.retryAll()
            if result.recovered > 0 {
                await MainActor.run {
                    showToast("已恢复 \(result.recovered) 张暂存照片到 APP 相册")
                }
            }
        }
    }

    private func saveCaptureDirectly(_ capture: CapturedPhoto) {
        let currentStock = stock, lut = cubeLUT
        let currentAdj = adj   // 光圈保留：成片虚化
        let hdrOn = camera.hdrEnabled
        // 照片说明只写机型·滤镜（续批六十六），
        // 不再拼模式/像素/裁切机器标记与强度
        showToast("保存中…")
        let saveStart = CFAbsoluteTimeGetCurrent()
        // 成片背压（续批五十七）：处理+编码+写库在后台
        // 槽内排队（热/低电量收紧并发），快门已释放、
        // 缩略图已先行更新，登记在 process 内即时完成
        Task.detached(priority: .userInitiated) {
          await FilmProcessor.shared.withRenderSlotAsync {
            // 原生无修改直通系统原文件：不解码、不重编码，
            // P3/HDR gain map/EXIF/Live 配对标识原样保留，
            // 这是与系统相机同画质的唯一路径。条件任一不满足
            // （胶片/油润去锐化/水印/画幅裁切/手动
            // 镜像）走下方处理管线。
            let cropNeeded: Bool = {
                guard let aspect = capture.cropAspect, aspect > 0 else {
                    return false
                }
                let e = capture.orientedImage.extent
                return e.height > 0
                    && abs(e.width / e.height - aspect) >= 0.01
            }()
            // HDR 关时原文件仍带 gain map，直通会违背开关，走管线剥离
            if hdrOn, currentAdj.originalMode, currentAdj.sharpeningEnabled,
               currentAdj.aperture >= 15.9,
               currentAdj.markStyle == .off,
               !cropNeeded, capture.originalDataIsDisplayReady,
               let originalData = capture.originalData {
                do {
                    // 原文件已有 GPS 就不写（写了要重编码一代）；
                    // 无 GPS 才把拍摄位置嵌入（0.98 保 gain map）
                    let needsGPS = PhotoSaver.gpsLocation(from: originalData) == nil
                    _ = try PhotoSaver.AppAlbum.save(
                        jpeg: originalData,
                        rawData: capture.rawData,
                        liveMovieURL: capture.liveURL,
                        location: needsGPS
                            ? (capture.location
                               ?? LocationTracker.shared.latestLocation)
                            : nil,
                        // 直通也写滤镜名「原生」（与地点同一次
                        // 元数据嵌入、gain map 保留）：旧版写 nil，
                        // 相册信息卡显示「滤镜未记录（旧照片）」，
                        // 与油润「油润直出」分不开
                        filterName: "原生",
                        metadata: nil,
                        liveContentIdentifier: capture.liveContentIdentifier)
                    BootLog.write("captureTiming saveDirect ms=\(Int((CFAbsoluteTimeGetCurrent() - saveStart) * 1000))")
                    await MainActor.run {
                        Haptics.success()
                        showToast(capture.rawData != nil
                                  ? "已存 APP 相册（原文件 + RAW）"
                                  : "已存 APP 相册，点相册可导出")
                    }
                } catch {
                    let queued = SaveRecovery.enqueue(
                        jpeg: originalData,
                        rawData: capture.rawData,
                        liveMovieURL: capture.liveURL,
                        filterName: "原生",
                        location: capture.location,
                        liveContentIdentifier:
                            capture.liveContentIdentifier)
                    await MainActor.run {
                        showToast(queued
                            ? "保存失败，已暂存待自动恢复"
                            : "保存失败，请重试")
                    }
                }
                return
            }
            var base = capture.orientedImage
            if let aspect = capture.cropAspect, aspect > 0 {
                let e = base.extent
                let current = e.width / e.height
                if abs(current - aspect) >= 0.01 {
                    let size = current > aspect
                        ? CGSize(width: e.height * aspect, height: e.height)
                        : CGSize(width: e.width, height: e.width / aspect)
                    base = base.cropped(to: CGRect(
                        x: e.midX - size.width / 2, y: e.midY - size.height / 2,
                        width: size.width, height: size.height))
                }
            }
            // 光圈深度/抠图同步裁切（与 gain map 同理按比例）
            func croppedAux(_ aux: CIImage?) -> CIImage? {
                guard let aux, base.extent != capture.orientedImage.extent,
                      capture.orientedImage.extent.width > 0,
                      capture.orientedImage.extent.height > 0
                else { return aux }
                let sx = aux.extent.width / capture.orientedImage.extent.width
                let sy = aux.extent.height / capture.orientedImage.extent.height
                let e = base.extent
                return aux.cropped(to: CGRect(
                    x: (e.origin.x - capture.orientedImage.extent.origin.x) * sx
                        + aux.extent.origin.x,
                    y: (e.origin.y - capture.orientedImage.extent.origin.y) * sy
                        + aux.extent.origin.y,
                    width: e.width * sx, height: e.height * sy))
            }
            let depthCropped = croppedAux(capture.depthImage)
            let matteCropped = croppedAux(capture.matteImage)
            let focalMM = DepthSidecar.focalLengthMM(
                fromMetadata: capture.metadata)
            // 拍照提速：深度 sidecar（PNG 编码+JSON）与滤镜
            // 处理/HEIF 编码并行，旧版串行排在编码之后；
            // 只在有深度/抠图时才起任务，无光圈零开销
            let sidecarTask: Task<Data?, Never>? =
                (depthCropped != nil || matteCropped != nil)
                ? Task.detached(priority: .utility) {
                    DepthSidecar.make(
                        aperture: currentAdj.aperture,
                        focus: capture.focusPoint,
                        depth: depthCropped,
                        matte: matteCropped,
                        focalLengthMM: focalMM,
                        originalData: capture.originalData)
                  }
                : nil
            let processed = FilmProcessor.shared.process(
                base, stock: currentStock, adj: currentAdj, cubeLUT: lut,
                seed: CGFloat.random(in: 0...100),
                focusPoint: capture.focusPoint,
                depthImage: depthCropped,
                matteImage: matteCropped,
                focalLengthMM: focalMM,
                visionDepthFallback: true)
            // gain map 同步裁切；HDR 关不写、开必保留
            var gainMap = hdrOn ? capture.hdrGainMapImage : nil
            // Live 静图 HDR（续批六十九）：静图取预览帧
            // 无系统 gain map，HDR 开时按处理后高光
            // 合成 gain map 写回 HEIF，相册大图 EDR
            // 提亮与照片档同口径；合成失败回退 SDR
            // HEIF 不丢图。亮度掩膜 0.55 以下为 0、
            // 高光渐入，1/4 分辨率够增益平滑
            if gainMap == nil, hdrOn, capture.isLiveCameraCapture {
                let lum = processed.applyingFilter(
                    "CIColorMatrix", parameters: [
                        "inputRVector": CIVector(
                            x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                        "inputGVector": CIVector(
                            x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                        "inputBVector": CIVector(
                            x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
                let mask = lum.applyingFilter(
                    "CIToneCurve", parameters: [
                        "inputPoint0": CIVector(x: 0, y: 0),
                        "inputPoint1": CIVector(x: 0.55, y: 0),
                        "inputPoint2": CIVector(x: 0.75, y: 0.3),
                        "inputPoint3": CIVector(x: 0.9, y: 0.7),
                        "inputPoint4": CIVector(x: 1, y: 1)])
                gainMap = mask.transformed(by: CGAffineTransform(
                    scaleX: 0.25, y: 0.25))
                BootLog.write("live synthetic gain map for HDR still")
            }
            if let gain = gainMap, base.extent != capture.orientedImage.extent,
               capture.orientedImage.extent.width > 0,
               capture.orientedImage.extent.height > 0 {
                let sx = gain.extent.width / capture.orientedImage.extent.width
                let sy = gain.extent.height / capture.orientedImage.extent.height
                let e = base.extent
                gainMap = gain.cropped(to: CGRect(
                    x: (e.origin.x - capture.orientedImage.extent.origin.x) * sx
                        + gain.extent.origin.x,
                    y: (e.origin.y - capture.orientedImage.extent.origin.y) * sy
                        + gain.extent.origin.y,
                    width: e.width * sx, height: e.height * sy))
            }
            // 导出像素 = 裁切后原图尺寸（水印绘制 scale=1，见 MarkExportRenderer）
            // HDR 优先 HEIF+gain map（屏幕高亮），失败回退 JPEG
            // Live 静图无 gain map 也走 HEIF 对齐原生格式
            // （旧链路回退 JPEG）；编码失败再回退 JPEG
            guard let jpeg = FilmProcessor.shared.renderHEIF(
                    processed, gainMap: gainMap, adj: currentAdj)
                ?? (capture.isLiveCameraCapture
                    ? FilmProcessor.shared.renderHEIFStill(
                        processed, adj: currentAdj)
                    : nil)
                ?? MarkExportRenderer.jpeg(processed: processed,
                                           adj: currentAdj)
            else {
                // 编码失败不丢图：系统原文件进恢复队列，
                // 重试时以原片入册（滤镜效果缺失好过丢照片）
                let queued = capture.originalData.map {
                    SaveRecovery.enqueue(
                        jpeg: $0, rawData: capture.rawData,
                        liveMovieURL: capture.liveURL,
                        filterName: "原生",
                        location: capture.location,
                        liveContentIdentifier:
                            capture.liveContentIdentifier)
                } ?? false
                await MainActor.run {
                    showToast(queued
                        ? "保存失败，已暂存待自动恢复"
                        : "保存失败，请重试")
                }
                return
            }
            do {
                let sidecar: Data? = await sidecarTask?.value ?? nil
                // 地点：拍摄瞬间定格的 capture.location（CameraManager
                // 快门时取 LocationTracker 最新定位），无定格时退而取
                // 保存当下最新定位（拍后数秒内，仍是拍摄地点）
                _ = try PhotoSaver.AppAlbum.save(
                    jpeg: jpeg,
                    rawData: capture.rawData,
                    liveMovieURL: capture.liveURL,
                    location: capture.location
                        ?? LocationTracker.shared.latestLocation,
                    // 滤镜名写 EXIF，相册上滑信息卡快速对比
                    filterName: currentAdj.originalMode
                            ? (currentAdj.sharpeningEnabled
                               ? "原生" : "油润直出")
                            : "\(currentStock.cameraName) · \(currentStock.name)",
                    // 相机/镜头/ISO/焦距/EV/快门写回成片 EXIF
                    metadata: capture.metadata,
                    liveContentIdentifier: capture.liveContentIdentifier,
                    depthSidecar: sidecar)
                BootLog.write("captureTiming saveProcessed ms=\(Int((CFAbsoluteTimeGetCurrent() - saveStart) * 1000))")
                await MainActor.run {
                    Haptics.success()
                    showToast(capture.rawData != nil
                              ? "已存 APP 相册（成片 + RAW）"
                              : "已存 APP 相册，点相册可导出")
                }
            } catch {
                let queued = SaveRecovery.enqueue(
                    jpeg: jpeg, rawData: capture.rawData,
                    liveMovieURL: capture.liveURL,
                    filterName: currentAdj.originalMode
                            ? (currentAdj.sharpeningEnabled
                               ? "原生" : "油润直出")
                            : "\(currentStock.cameraName) · \(currentStock.name)",
                    location: capture.location,
                    liveContentIdentifier:
                        capture.liveContentIdentifier)
                await MainActor.run {
                    showToast(queued
                        ? "保存失败，已暂存待自动恢复"
                        : "保存失败：\(error.localizedDescription)")
                }
            }
          }
        }
    }

    // MARK: 顶栏二级菜单（统一液态玻璃选择卡，一次只开一个不重叠）

    /// 点顶栏按钮：开对应二级菜单；再点同一按钮收起；点其他按钮直接切换。
    /// 同时关掉底部面板，避免上下菜单重叠。
    private func toggleTopMenu(_ menu: TopMenu) {
        withAnimation(glassSpring) {
            showFilmDrawer = false
            showControlPanel = false
            showAperture = false
            topMenu = topMenu == menu ? nil : menu
        }
        Haptics.impact(.light)
    }

    private func closeTopMenu() {
        withAnimation(glassSpring) { topMenu = nil }
    }

    /// 任何菜单下滑返回上一级/隐藏（Fu 要求）：纵向下滑过阈值
    /// 且纵向占主导才触发，不抢横滑/滑杆；simultaneous 不挡按钮。
    private func swipeDownToDismiss(_ action: @escaping () -> Void) -> some Gesture {
        DragGesture(minimumDistance: 30)
            .onEnded { value in
                if value.translation.height > 60,
                   value.translation.height > abs(value.translation.width) {
                    action()
                }
            }
    }

    /// 二级菜单浮层：顶栏高度区域不拦截点按（可直接切换/收起菜单），
    /// 其余区域点按收起；选择卡贴顶栏正下方展开，不压底部控件。
    private func topMenuPanel(_ menu: TopMenu) -> some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                Color.clear.frame(height: 66) // 顶栏底 48 + 空隙 14（续批七十四再下移），遮罩硬边不黏按钮
                    .allowsHitTesting(false)
                // 透明拦截层：只管点外收起，不再全屏压暗（爸爸：只突出面板）
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { closeTopMenu() }
            }
            topMenuCard(menu)
                // 菜单间直接切换不销毁重建整卡（续批三十二）：
                // 同一外壳内容交叉淡换+尺寸弹簧，玻璃形变连贯；
                // menuDrop 只管出现/消失
                .contentTransition(.opacity)
                .animation(glassSpring, value: menu)
                .transition(.menuDrop)
                .simultaneousGesture(swipeDownToDismiss { closeTopMenu() })
                .padding(.top, 66) // 按钮下方 18pt 空隙（续批七十四），不与按钮连体
                .frame(maxWidth: .infinity, alignment: menu.alignment)
                .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private func topMenuCard(_ menu: TopMenu) -> some View {
        switch menu {
        case .stabilization: stabilizationMenuCard
        case .flash: flashMenuCard
        case .macro: macroMenuCard
        case .aspect: aspectMenuCard
        case .format: formatPanelCard
        case .hdr: hdrMenuCard
        case .torch: torchMenuCard
        case .videoFormat: videoFormatMenuCard
        }
    }

    /// 选择卡外壳：标题 + 分段选项 + 说明，统一液态玻璃
    private func menuCard<Content: View>(_ menu: TopMenu, title: String,
                                         note: String? = nil,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.caption.bold())
                .foregroundStyle(Color.appPrimaryText.opacity(0.65))
            content()
            if let note {
                Text(note).font(.caption2)
                    .foregroundStyle(Color.appPrimaryText.opacity(0.55))
            }
        }
        .padding(18)
        .frame(width: menu.cardWidth)
        .liquidGlassSurface(cornerRadius: GlassRadius.large)
        .shadow(color: .black.opacity(0.16), radius: 10, y: 5)
        // 续批七十：不挂 morphID，菜单与顶栏按钮不连体融合
        .contentShape(RoundedRectangle(cornerRadius: GlassRadius.large, style: .continuous))
        .onTapGesture {}
    }

    /// 分段选项行（单层：不再套外层液态玻璃胶囊底，
    /// 每个选项自带一层底，选中橙底、未选淡底）
    private func menuSegments<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
    }

    /// 防抖菜单只属于 Live 相机；纯视频模式无防抖入口。
    private var stabilizationMenuCard: some View {
        menuCard(.stabilization, title: "防抖",
                 note: "Live 防抖默认关闭，手动开启；48MP 不支持实况防抖，开防抖自动切 24MP，关防抖恢复") {
            menuSegments {
                ForEach(LiveStabilizationLevel.allCases) { level in
                    segmentButton(level.label,
                                  selected: camera.liveStabilization == level) {
                        camera.setLiveStabilization(level)
                        closeTopMenu()
                    }
                }
            }
        }
    }

    private var flashMenuCard: some View {
        menuCard(.flash, title: "闪光灯") {
            menuSegments {
                segmentButton("关闭", selected: camera.flashMode == .off) {
                    camera.flashMode = .off
                    showToast("闪光灯关"); closeTopMenu()
                }
                segmentButton("打开", selected: camera.flashMode == .on) {
                    camera.flashMode = .on
                    showToast("闪光灯开"); closeTopMenu()
                }
                segmentButton("自动", selected: camera.flashMode == .auto) {
                    camera.flashMode = .auto
                    showToast("闪光灯自动"); closeTopMenu()
                }
            }
        }
    }

    /// 微距弹窗（Fu 2026-12-31 定版）：与闪光/HDR 同款
    /// 顶栏液态玻璃选择卡，点顶栏花朵呼出，两档自动/关：
    /// 自动靠近切入远离切回，关生效中立即切回且不再
    /// 自动触发。不设强制开档。
    private var macroMenuCard: some View {
        menuCard(.macro, title: "微距",
                 note: macroMenuNote) {
            menuSegments {
                segmentButton("自动",
                              selected: camera.macroMode == .auto) {
                    camera.setMacroMode(.auto)
                    showToast("自动微距")
                    closeTopMenu()
                }
                segmentButton("关",
                              selected: camera.macroMode == .off) {
                    camera.setMacroMode(.off)
                    showToast("微距已关闭，不再自动触发")
                    closeTopMenu()
                }
            }
        }
    }

    private var macroMenuNote: String {
        switch camera.macroMode {
        case .auto:
            return camera.isMacroActive
                ? "自动微距生效中，远离主体自动切回"
                : "靠近主体时自动切微距，远离自动切回"
        case .off:
            return "已关闭，不会自动触发微距"
        }
    }

    private var aspectMenuCard: some View {
        menuCard(.aspect, title: "画幅",
                 note: camera.position == .front
                    ? "旋转构图竖握拍 4:3，前置专属" : nil) {
            VStack(alignment: .leading, spacing: 10) {
                menuSegments {
                    ForEach(CaptureAspect.allCases, id: \.label) { option in
                        segmentButton(option.label,
                                      selected: !frontLandscapeActive && aspect == option) {
                            if frontLandscapeActive {
                                camera.setFrontLandscapeSim(false)
                            }
                            withAnimation(glassSpring) { aspect = option }
                            camera.captureAspect = option.value
                            showToast("画幅 \(option.label)")
                            closeTopMenu()
                        }
                    }
                }
                if camera.position == .front {
                    menuSegments {
                        segmentButton("竖构图", selected: !frontLandscapeActive) {
                            camera.setFrontLandscapeSim(false)
                            closeTopMenu()
                        }
                        segmentButton("旋转构图 4:3", selected: frontLandscapeActive) {
                            camera.setFrontLandscapeSim(true)
                            showToast("旋转构图 4:3")
                            closeTopMenu()
                        }
                    }
                }
            }
        }
    }

    private var hdrMenuCard: some View {
        menuCard(.hdr, title: "HDR",
                 note: "开：亮堂保留明暗；关：不写 HDR 高光层") {
            menuSegments {
                segmentButton("关闭", selected: !camera.hdrEnabled) {
                    camera.hdrEnabled = false
                    showToast("HDR 关"); closeTopMenu()
                }
                segmentButton("开启", selected: camera.hdrEnabled) {
                    camera.hdrEnabled = true
                    showToast("HDR 开"); closeTopMenu()
                }
            }
        }
    }

    private var torchMenuCard: some View {
        menuCard(.torch, title: "常亮灯") {
            menuSegments {
                segmentButton("关闭", selected: !camera.torchOn) {
                    camera.setTorch(false); closeTopMenu()
                }
                segmentButton("开启", selected: camera.torchOn) {
                    camera.setTorch(true); closeTopMenu()
                }
            }
        }
    }

    private var videoFormatMenuCard: some View {
        menuCard(.videoFormat,
                 title: captureMode == .live ? "Live 格式" : "视频格式",
                 note: captureMode == .live
                    ? "点按即拍 Live 动图；防抖在顶栏手动开"
                    : "原生相机录制，不套滤镜、不要防抖") {
            VStack(alignment: .leading, spacing: 10) {
                menuSegments {
                    ForEach([VideoFormatOption.hd30, .hd60]) { option in
                        segmentButton(option.label,
                                      selected: camera.videoFormat == option) {
                            camera.setVideoFormat(option)
                            closeTopMenu()
                        }
                    }
                }
                menuSegments {
                    ForEach([VideoFormatOption.uhd30, .uhd60]) { option in
                        segmentButton(option.label,
                                      selected: camera.videoFormat == option) {
                            camera.setVideoFormat(option)
                            closeTopMenu()
                        }
                    }
                }
            }
        }
    }


    // MARK: 顶栏（照片闪光/微距/HDR/画幅/格式；Live 微距/帧率/防抖；视频常亮/格式）

    private var topBar: some View {
        HStack(spacing: 12) {
            if captureMode == .live {
                // Live 顶栏：帧率 / 防抖 / 设置，防抖在设置与
                // 帧率之间（Fu 定版），默认关手动开
                Spacer()
                if camera.isLiveSynthesizing {
                    Text("Live中").font(.caption.bold())
                        .foregroundStyle(Color.sunset)
                        .transition(.opacity)
                }
                if camera.position != .front {
                    macroTopButton
                        .transition(.opacity)
                }
                videoFormatTopButton
                    .transition(.opacity)
                stabilizationTopButton
                    .transition(.opacity)
            } else if captureMode == .video {
                // 视频顶栏：闪光灯常亮 + 视频格式；不显示拍照的 Live/画幅/HEIF/HDR
                torchTopButton
                    .transition(.opacity)
                Spacer()
                if camera.isRecording {
                    HStack(spacing: 6) {
                        Circle().fill(.red).frame(width: 10, height: 10)
                        RecordingClockHost(clock: camera.recordingClock)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .liquidGlass(cornerRadius: 999)
                    .transition(.opacity)
                }
                videoFormatTopButton
                    .transition(.opacity)
            } else {
                // 照片档顶栏（Fu 2026-12-31 定版）：闪光最前，
                // 微距小图标在闪光与 HDR 中间，其后画幅/格式
                flashTopButton
                if camera.position != .front {
                    macroTopButton
                }
                hdrTopButton
                aspectTopButton
                formatTopButton
                Spacer(minLength: 0)
            }

            // 设置齿轮放最后
            settingsTopButton
        }
        .font(.system(size: 14, weight: .semibold))
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 2)
        // 防抖图标显隐时其余按钮平滑补位，不跳不留空；
        // 顶栏各图标状态/打开态统一点选过渡，不生硬跳变
        // 切镜头相关状态（像素档/防抖档）不挂隐式动画，
        // 当帧直达不拖尾；只保留菜单开合与模式切换过渡
        .animation(.tapSelect, value: topMenu)
        .animation(.tapSelect, value: captureMode)
    }

    /// Live 防抖按钮：点开二级菜单选 关闭/一级/二级/三级。
    /// 只在 Live 顶栏出现；纯视频模式无此按钮。
    private var stabilizationTopButton: some View {
        // 图标显示实际生效档（封顶/降级后如实显示，不拿偏好档冒充）
        let level = camera.actualStabilization
        return Button {
            toggleTopMenu(.stabilization)
        } label: {
            VStack(spacing: 1) {
                ZStack {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 14, weight: .semibold))
                    if level == .off {
                        Image(systemName: "line.diagonal")
                            .appIcon(size: 18)
                    }
                }
                Text(level.label)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(level != .off ? Color.sunset : .gray)
            .frame(width: 44, height: 44)
            .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("防抖 \(level.label)，点开选择")
    }

    private var torchTopButton: some View {
        Button {
            toggleTopMenu(.torch)
        } label: {
            Image(systemName: camera.torchOn ? "bolt.fill" : "bolt.slash.fill")
                .foregroundStyle(camera.torchOn ? Color.sunset : .gray)
                .frame(width: 44, height: 44)
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("常亮灯，点开选择")
    }

    private var videoFormatTopButton: some View {
        Button {
            toggleTopMenu(.videoFormat)
        } label: {
            Text(camera.videoFormat.label)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.appPrimaryText)
                .frame(width: 68, height: 44)
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("视频格式 \(camera.videoFormat.label)，点开选择")
    }


    private var settingsTopButton: some View {
        Button {
            withAnimation(.pageSpring) {
                topMenu = nil
                showSettings = true
            }
            Haptics.impact(.light)
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.appPrimaryText.opacity(0.85))
                .frame(width: 36, height: 36)
                .liquidGlass(cornerRadius: 999, interactive: true)
                .frame(width: 44, height: 44)
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("设置")
    }

    private var flashTopButton: some View {
        Button {
            toggleTopMenu(.flash)
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: camera.flashMode == .off ? "bolt.slash.fill" : "bolt.fill")
                    .foregroundStyle(camera.flashMode == .off ? .gray : Color.sunset)
                if camera.flashMode == .auto {
                    Text("A").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(width: 14, height: 14)
                        .background(Color.white, in: Circle())
                        .offset(x: 6, y: 4)
                }
            }
            .frame(width: 44, height: 44)
            .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("闪光灯，点开选择")
    }

    /// 微距小图标（Fu 2026-12-31）：顶栏闪光与 HDR 中间，
    /// 后置常驻。自动未生效呈日落橙花，生效中橙底黑花，
    /// 关呈正常配色加斜杠；点按呼出自动/关两档弹窗。
    private var macroTopButton: some View {
        Button {
            toggleTopMenu(.macro)
        } label: {
            ZStack {
                if camera.isMacroActive {
                    Circle()
                        .fill(Color.sunset)
                        .frame(width: 28, height: 28)
                }
                Image(systemName: "camera.macro")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(
                        camera.isMacroActive
                            ? AppTheme.onAccent
                            : camera.macroMode == .auto
                                ? Color.sunset
                                : Color.appPrimaryText)
            }
            .frame(width: 44, height: 44)
            .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(macroAccessibilityLabel)
        .accessibilityAddTraits(
            camera.macroMode != .off
                ? [.isButton, .isSelected] : .isButton)
        .animation(.spring(response: 0.35, dampingFraction: 0.85),
                   value: camera.isMacroActive)
        .animation(.spring(response: 0.35, dampingFraction: 0.85),
                   value: camera.macroMode)
    }

    private var macroAccessibilityLabel: String {
        switch camera.macroMode {
        case .auto:
            return camera.isMacroActive
                ? "自动微距生效中，点开选择"
                : "自动微距，点开选择"
        case .off:
            return "微距已关闭，点开选择"
        }
    }

    /// 开始倒计时：大数字逐秒显示，结束自动拍（复用 capturePhoto）
    private func startCountdown() {
        cancelCountdown()
        withAnimation(glassSpring) { countdownRemaining = timerSeconds }
        Haptics.impact(.light)
        countdownTask = Task { @MainActor in
            while let remaining = countdownRemaining, remaining > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                guard let current = countdownRemaining else { return }
                if current <= 1 {
                    countdownRemaining = nil
                    countdownTask = nil
                    Haptics.impact(.medium)
                    camera.capturePhoto()
                } else {
                    countdownRemaining = current - 1
                    Haptics.impact(.light)
                }
            }
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        withAnimation(glassSpring) { countdownRemaining = nil }
    }

    /// 倒计时大数字（可点取消按钮，或再点快门取消）
    @ViewBuilder private var countdownOverlay: some View {
        if let countdownRemaining {
            VStack(spacing: 14) {
                Text("\(countdownRemaining)")
                    .font(.system(size: 96, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.appPrimaryText)
                    .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
                    // 逐秒数字缩放淡入，不硬跳
                    .id(countdownRemaining)
                    .transition(.scale(scale: 1.25).combined(with: .opacity))
                Button {
                    cancelCountdown()
                    Haptics.impact(.light)
                    showToast("定时已取消")
                } label: {
                    Text("取消")
                        .font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, 22).padding(.vertical, 9)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
                .accessibilityLabel("取消定时拍摄")
            }
            .transition(.fadeScale)
            .animation(glassSpring, value: countdownRemaining)
        }
    }

    private var aspectTopButton: some View {
        Button {
            toggleTopMenu(.aspect)
        } label: {
            VStack(spacing: 1) {
                Image(systemName: frontLandscapeActive
                      ? "rectangle.ratio.4.to.3" : "rectangle.dashed")
                    .font(.system(size: 14, weight: .semibold))
                Text(frontLandscapeActive ? "4:3" : aspect.label)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(frontLandscapeActive ? Color.sunset : Color.appPrimaryText)
            .frame(width: 44, height: 44)
            .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(frontLandscapeActive
                            ? "旋转构图 4:3，点开选择画幅" : "画幅 \(aspect.label)，点开选择")
    }

    private var formatTopButton: some View {
        Button {
            toggleTopMenu(.format)
        } label: {
            VStack(spacing: 0) {
                Text(camera.rawEnabled ? "RAW" : "HEIF")
                    .font(.system(size: 14, weight: .semibold))
                Text("\(camera.displayResolution.rawValue)")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText.opacity(0.75))
            }
            .foregroundStyle(camera.rawEnabled ? Color.sunset : Color.appPrimaryText)
            .frame(width: ButtonSize.regular, height: ButtonSize.regular)
            .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("格式与像素，当前实际 \(camera.displayResolution.label)，点开选择")
    }

    /// HDR 开关常驻：开=黄色 HDR，关=灰色 HDR + 斜杠（与其他关闭按钮一致）
    private var hdrTopButton: some View {
        Button {
            toggleTopMenu(.hdr)
        } label: {
            ZStack {
                Text("HDR")
                    .font(.system(size: 14, weight: .semibold))
                if !camera.hdrEnabled {
                    Image(systemName: "line.diagonal")
                        .appIcon(size: 18)
                }
            }
            .foregroundStyle(camera.hdrEnabled ? Color.sunset : .gray)
            .frame(width: 44, height: 44)
            .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(camera.hdrEnabled ? "HDR 开，点开选择" : "HDR 关，点开选择")
    }

    // MARK: 格式像素二级菜单卡（普通/RAW + 12/24/48MP）

    /// 格式弹窗卡片本体（与定位修饰符拆开，避免长链类型检查超时）
    private var formatPanelCard: some View {
        VStack(alignment: .leading, spacing: 14) {
        Text("格式").font(.caption.bold()).foregroundStyle(Color.appPrimaryText.opacity(0.65))
        // 普通 / RAW：每拍可自由切换，RAW 存胶片成片 + 原始 RAW 两张
        menuSegments {
            segmentButton("普通", selected: !camera.rawEnabled) {
                camera.setRawEnabled(false)
                showToast("普通格式（只存胶片成片）")
            }
            segmentButton("RAW", selected: camera.rawEnabled, tint: Color.sunset) {
                camera.setRawEnabled(true)
                showToast(camera.rawEnabled
                          ? "RAW（存胶片成片 + RAW 原片两张）" : "当前不支持 RAW")
            }
            .disabled(!camera.rawSupported)
            .opacity(camera.rawSupported ? 1 : 0.35)
        }

        Text("像素").font(.caption.bold()).foregroundStyle(Color.appPrimaryText.opacity(0.65))
        menuSegments {
            ForEach(PhotoResolution.allCases) { option in
                segmentButton(option.label, selected: camera.resolution == option) {
                    camera.setResolution(option)
                }
                .disabled(camera.isSwitchingResolution || camera.state != .running
                          || Double(option.rawValue) > camera.availableMaxMP + 6)
                .opacity(Double(option.rawValue) > camera.availableMaxMP + 6 ? 0.35 : 1)
            }
            if camera.isSwitchingResolution {
                ProgressView().tint(Color.appPrimaryText).scaleEffect(0.8)
                    .padding(.horizontal, 4)
            }
        }

        // 脚注跟随实际预设/风格：选原生显示「原生」、油润显示「油润」，
        // 胶片显示当前相机 · 风格，不再残留上次风格名（如浓郁直出）。
        // 胶片模式下相机·风格+尺寸+成片信息拼一行超卡宽，旧版
        // lineLimit(1) 把滤镜介绍截断显示不全（Fu 2027-01-01）；
        // 改两行：第一行滤镜介绍、第二行尺寸信息，均不截断，
        // 卡片高度随内容自适应长高，不被下方元素遮挡。
        VStack(alignment: .leading, spacing: 3) {
            Text(currentLookName)
                .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
            Text("当前 \(camera.maxPhotoSizeText)"
                 + (camera.lastCaptureInfo.isEmpty ? "" : " · \(camera.lastCaptureInfo)"))
                .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(currentLookName)
        .transition(.opacity)
        .animation(.tapSelect, value: currentLookName)
        }
        .padding(18)
        .frame(width: 292)
        .liquidGlassSurface(cornerRadius: GlassRadius.large)
        // 续批七十：格式卡同样不与顶栏按钮连体
        .contentShape(RoundedRectangle(cornerRadius: GlassRadius.large, style: .continuous))
        .onTapGesture {}
    }

    /// 单层分段选项：选中橙底黑字、未选淡底白字，无外框套内框，
    /// 等宽铺满一行（与 menuSegments 配套，formatPanelCard 同样走这里）
    private func segmentButton(_ title: String, selected: Bool,
                               tint: Color = Color.sunset,
                               action: @escaping () -> Void) -> some View {
        Button {
            Haptics.impact(.light)
            withAnimation(.tapSelect) { action() }
        } label: {
            Text(title)
                .font(.subheadline.bold())
                .foregroundStyle(selected ? AppTheme.onAccent : Color.appPrimaryText.opacity(0.85))
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8).padding(.vertical, 9)
                // 菜单卡已是玻璃，分段用实色底免 glass-on-glass；
                // 选中落日橙底黑字，未选淡底（续批四十八）
                .background(selected ? tint : AppTheme.fill.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: GlassRadius.capsule,
                                                 style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: GlassRadius.capsule, style: .continuous))
                .scaleEffect(selected ? 1 : 0.98)
        }
        .animation(.tapSelect, value: selected)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "已选" : "")
    }

    // MARK: 取景（全屏宽 + 九宫格 + 水平仪 + 变焦胶囊；未就绪玻璃占位）

    private func preview(width: CGFloat, height: CGFloat) -> some View {
        // 不管什么画幅取景框在可用区上下居中（Fu 反馈：不能贴上边）；
        // 前置横构图时 effectiveAspectValue=4/3，取景框变横条居中
        let aspectHeight = width / effectiveAspectValue
        let previewHeight = min(aspectHeight, height)
        return ZStack {
          VStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack {
            if captureMode == .video, !camera.videoPipelineReady {
                // 懒加载占位：管线就绪校验通过前不绑定原生
                // 预览层（冷启动直点视频/切档重配期间），
                // 不拿未就绪会话句柄硬绑防闪退黑屏
                ZStack {
                    Color.black.opacity(0.55)
                    VStack(spacing: 14) {
                        ProgressView().tint(Color.appPrimaryText)
                        Text("视频准备中…")
                            .font(.subheadline)
                            .foregroundStyle(Color.appPrimaryText.opacity(0.8))
                    }
                }
                .transition(.opacity)
            } else if camera.state == .running, captureMode == .video {
                // 视频原生管线：预览层直连会话，不套帧处理
                NativeVideoPreviewView(session: camera.captureSession)
                    .transition(.opacity)
            } else if camera.state == .running {
                FilmPreviewView(camera: camera, stock: stock,
                                adj: previewAdj, cubeLUT: cubeLUT,
                                zebra: showZebra && captureMode == .photo
                                    && !adj.originalMode && !holdOriginal,
                                // 取景框原生：视频直通原帧；原片直通；
                                // 按住看原图时长按直通，松手恢复模拟
                                rawPreview: captureMode == .video || holdOriginal
                                    || (captureMode == .photo && adj.originalMode
                                        && adj.aperture >= 15.9),
                                focusPoint: focusImagePoint,
                                hdrPreview: camera.hdrEnabled
                                    && captureMode != .video,
                                // Live 取景与视频一样亮（续批六十九）：
                                // 胶片预览续批六十一压 SDR，Live 档
                                // 单独走 EDR 提亮，滤镜照常套
                                brightPreview: captureMode == .live,
                                // 预览降级（续批五十）：面板开/
                                // 高倍裁切/暗光高 ISO 时降采样
                                // 保帧率，成片仍全分辨率管线
                                // 光圈面板/光圈开时同样降采样：
                                // 逐帧虚化是预览最重路径，854
                                // 宽调整滑杆卡顿，640 保帧率，
                                // 成片仍全分辨率（Fu 反馈）
                                previewFPS: (idlePreview
                                    || camera.thermalState == .serious
                                    || camera.thermalState == .critical
                                    || ProcessInfo.processInfo
                                        .isLowPowerModeEnabled) ? 30
                                    : camera.thermalState == .fair
                                        ? 45 : 60,
                                idlePreview: idlePreview,
                                reducedPreview: anyPanelOpen
                                    || showAperture
                                    || adj.aperture < 15.9
                                    || camera.zoom >= 2
                                    || camera.currentISO
                                        >= LumenConstants.previewDegradeISO
                                    || camera.thermalState == .serious
                                    || camera.thermalState == .critical
                                    || ProcessInfo.processInfo
                                        .isLowPowerModeEnabled)
                // Equatable：参数没变时 SwiftUI 整棵跳过，
                // 不再因无关状态发布反复 updateUIView
                .equatable()
                .transition(.opacity)
            } else {
                placeholder
                    .transition(.opacity)
            }

            if camera.state == .running && captureMode == .photo && !holdOriginal {
                MarkPreviewOverlay(adj: adj)
                    .equatable()
                    .frame(width: width, height: previewHeight)
                    .transition(.opacity)
            }
            if holdOriginal && captureMode == .photo {
                VStack {
                    Text("原图")
                        .font(.caption.bold()).foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .liquidGlass(cornerRadius: 999)
                        .padding(.top, 12)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            if camera.state == .running && showGrid {
                gridOverlay.allowsHitTesting(false)
                    .transition(.opacity)
            }
            if camera.state == .running && showLevel {
                levelOverlay.allowsHitTesting(false)
                    .transition(.opacity)
            }
            if camera.isInterrupted {
                VStack {
                    Text("相机被系统打断，恢复中…")
                        .font(.caption.bold())
                        .foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .liquidGlass(cornerRadius: 999)
                        .padding(.top, 12)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            if camera.state == .running && showHistogram {
                VStack {
                    HStack { histogramOverlay; Spacer() }
                    Spacer()
                }
                .padding(12)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            if let focusPoint {
                // 对焦框：落日橙（App 配色）方框 + 四边中点内 tick
                ZStack {
                    Rectangle()
                        .stroke(Color.sunset,
                                lineWidth: camera.aeAfLocked ? 2.2 : 1.2)
                        .frame(width: 68, height: 68)
                    if camera.aeAfLocked {
                        Text("AE/AF 锁定")
                            .font(.caption2.bold())
                            .foregroundStyle(AppTheme.onAccent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.sunset, in: Capsule())
                            .offset(y: -48)
                    }
                    ForEach(0..<4, id: \.self) { i in
                        Rectangle()
                            .fill(Color.sunset)
                            .frame(width: i % 2 == 0 ? 1.2 : 7,
                                   height: i % 2 == 0 ? 7 : 1.2)
                            .offset(x: i == 1 ? -30.5 : (i == 3 ? 30.5 : 0),
                                    y: i == 0 ? -30.5 : (i == 2 ? 30.5 : 0))
                    }
                }
                .shadow(color: .black.opacity(0.35), radius: 1)
                .position(focusPoint)
                .allowsHitTesting(false)
                .transition(.scale(scale: 1.25).combined(with: .opacity))
            }
            if showAperture && camera.state == .running {
                apertureOverlay
                    .transition(.fadeScale)
                    .animation(glassSpring, value: showAperture)
            }
            if showFocusExposure, let focusPoint,
               camera.state == .running, captureMode == .photo {
                focusExposureSun(at: focusPoint, width: width)
                    .transition(.opacity)
            }
            }
            .frame(width: width, height: previewHeight)
            .clipped()
            Spacer(minLength: 0)
          }
        }
        .frame(width: width, height: height)
        .overlay(alignment: .bottom) {
            // 菜单打开时隐藏变焦胶囊，避免和菜单重合（Fu 反馈）
            if !anyPanelOpen {
                zoomCapsule.padding(.bottom, (height - previewHeight) / 2 + 14)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            // 前置双钮（照原相机图）：左=双箭头扩/收视野（广角全幅/
            // 裁切收窄），右=旋转取景框（人像框+双弯箭头，切竖/横构图）。
            // 仅前置照片模式；后置不出现。原前置 1× 胶囊已取消。
            if camera.position == .front && captureMode == .photo
                && camera.state == .running && !anyPanelOpen {
                HStack(spacing: 14) {
                    Button {
                        withAnimation(.tapSelect) {
                            camera.setFrontWide(!camera.frontWide)
                        }
                        Haptics.impact(.light)
                        showToast(camera.frontWide
                                  ? "扩大视野 · 广角全幅"
                                  : "收窄视野 · 裁切放大")
                    } label: {
                        Image(systemName: camera.frontWide
                              ? "arrow.down.right.and.arrow.up.left"
                              : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(camera.frontWide ? Color.sunset : Color.appPrimaryText)
                            .frame(width: 48, height: 48)
                            .liquidGlass(cornerRadius: 999, interactive: true)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel(camera.frontWide ? "收窄视野" : "扩大视野")
                    Button {
                        withAnimation(glassSpring) {
                            camera.setFrontLandscapeSim(!camera.frontLandscapeSim)
                        }
                        Haptics.impact(.light)
                        showToast(camera.frontLandscapeSim
                                  ? "4:3 构图" : "竖构图 \(aspect.label)")
                    } label: {
                        RotateFrameIcon(active: frontLandscapeActive)
                            .frame(width: 48, height: 48)
                            .liquidGlass(cornerRadius: 999, interactive: true)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel(frontLandscapeActive
                                        ? "切回竖构图" : "旋转取景框")
                }
                .padding(.bottom, (height - previewHeight) / 2 + 66)
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { location in
            guard camera.state == .running else { return }
            let topInset = (height - previewHeight) / 2
            guard location.y >= topInset, location.y <= topInset + previewHeight else { return }
            // 对焦框立即出现（不等设备回调），点哪框哪
            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                focusPoint = location
            }
            Haptics.impact(.light)
            // 取景框坐标 -> 成片坐标：预览 aspect-fill 裁掉
            // 一部分画面，不扣裁切点边缘会对到画面外侧主体
            let frameAspect = width / max(previewHeight, 1)
            let imageAspect = max(camera.previewAspect, 0.1)
            let visibleW = min(1, frameAspect / imageAspect)
            let visibleH = min(1, imageAspect / frameAspect)
            let nx = location.x / max(width, 1)
            let ny = (location.y - topInset) / max(previewHeight, 1)
            let imagePoint = CGPoint(
                x: 0.5 + (nx - 0.5) * visibleW,
                y: 0.5 + (ny - 0.5) * visibleH)
            focusImagePoint = imagePoint
            if camera.aeAfLocked { showToast("AE/AF 已解锁") }
            camera.focus(at: imagePoint)
            // 对焦后曝光小太阳短暂出现（原生式），2.5s 自动藏
            withAnimation(.tapSelect) { showFocusExposure = true }
            focusExposureSunOffset = 0
            scheduleFocusExposureHide()
        }
        .gesture(MagnificationGesture()
            .onChanged { value in
                guard camera.state == .running else { return }
                guard !camera.isCapturing else { return }
                if pinchBaseZoom == nil { pinchBaseZoom = camera.zoom }
                camera.setDisplayZoom((pinchBaseZoom ?? 1) * value,
                                         optimisticZoom: false)
            }
            .onEnded { _ in pinchBaseZoom = nil })
        // 胶片抽屉不再由取景上滑呼出（续批三十八）：上滑
        // 极易误触；风格选择在六点面板内完成（续批四十）
        // 按住看原图：长按 0.3s 后预览直通原图，松手恢复；
        // simultaneous 不抢点按对焦（tap 仍走 onTapGesture）
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.3, maximumDistance: 12)
                .sequenced(before: DragGesture(minimumDistance: 0))
                .onChanged { value in
                    guard case .second(true, let drag) = value,
                          captureMode == .photo else { return }
                    if !adj.originalMode, !holdOriginal,
                       !camera.aeAfLocked {
                        withAnimation(.tapSelect) { holdOriginal = true }
                        Haptics.impact(.light)
                    }
                    // 续批四十九：继续按住满约 0.95 秒锁 AE/AF
                    // （0.3 秒看原图与锁定分档不冲突）；松手取消，
                    // 锁定后震动+框上标签确认，点按解锁
                    guard aeAfLockTask == nil,
                          !camera.aeAfLocked,
                          let location = drag?.location else { return }
                    let topInset = (height - previewHeight) / 2
                    guard location.y >= topInset,
                          location.y <= topInset + previewHeight
                    else { return }
                    aeAfLockTask = Task { @MainActor in
                        try? await Task.sleep(
                            nanoseconds: 650_000_000)
                        guard !Task.isCancelled else { return }
                        aeAfLockTask = nil
                        withAnimation(.tapSelect) {
                            holdOriginal = false
                            focusPoint = location
                        }
                        let frameAspect = width / max(previewHeight, 1)
                        let imageAspect = max(camera.previewAspect, 0.1)
                        let visibleW = min(1, frameAspect / imageAspect)
                        let visibleH = min(1, imageAspect / frameAspect)
                        let nx = location.x / max(width, 1)
                        let ny = (location.y - topInset)
                            / max(previewHeight, 1)
                        let imagePoint = CGPoint(
                            x: 0.5 + (nx - 0.5) * visibleW,
                            y: 0.5 + (ny - 0.5) * visibleH)
                        focusImagePoint = imagePoint
                        camera.lockAEAF(at: imagePoint)
                        Haptics.success()
                        showToast("AE/AF 已锁定，点按解锁")
                    }
                }
                .onEnded { _ in
                    aeAfLockTask?.cancel()
                    aeAfLockTask = nil
                    withAnimation(.tapSelect) { holdOriginal = false }
                })
        .animation(glassSpring, value: effectiveAspectValue)
        // 取景就绪/占位、叠层显隐统一淡入淡出，不硬切
        .animation(glassSpring, value: camera.state)
        .animation(.tapSelect, value: holdOriginal)
        .animation(.tapSelect, value: showGrid)
        .animation(.tapSelect, value: showLevel)
        .animation(.tapSelect, value: showHistogram)
    }

    /// 九宫格线（原生三分线，静态 Equatable 视图）
    private var gridOverlay: some View {
        GridOverlayView().equatable()
    }

    /// 水平仪线（只依赖倾角，Equatable 视图）
    private var levelOverlay: some View {
        LevelOverlayHost(monitor: levelMonitor)
    }


    /// 曝光小太阳自动隐藏（官方式 2.5 秒；拖动续时，
    /// 拖动中不藏，松手后重新计 2.5 秒）
    private func scheduleFocusExposureHide() {
        focusExposureToken += 1
        let token = focusExposureToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if focusExposureToken == token,
               focusExposureDragStart == nil {
                withAnimation(.tapSelect) {
                    showFocusExposure = false
                }
            }
        }
    }

    /// 对焦曝光小太阳（续批七十二，照 Apple 原版）：对焦框
    /// 旁一条竖直细线，太阳落在线上，上下拖动沿线调曝光
    /// 补偿、松手回中；双击太阳归零。旧版框边斜连到太阳
    /// 的斜线已删。命中区透明放大好拖，视觉只有线+小太阳。
    private func focusExposureSun(at point: CGPoint,
                                  width: CGFloat) -> some View {
        // 太阳恒在框外侧：右侧放得下走右侧（原版），
        // 焦点贴右边缘时翻到左侧，线不压框、不出屏
        let x = point.x + 56 <= width - 20
            ? point.x + 56 : max(point.x - 56, 20)
        return ZStack {
            // 竖直曝光线总长 120pt（爸爸定，对齐系统
            // 约 120 多），太阳拖动行程 ±60 始终落在线上
            Rectangle()
                .fill(Color.sunset.opacity(0.85))
                .frame(width: 1, height: 120)
                .position(x: x, y: point.y)
                .allowsHitTesting(false)
            Image(systemName: "sun.max.fill")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(Color.sunset)
            .shadow(color: .black.opacity(0.45), radius: 2)
            .frame(width: 52, height: 122)
            .contentShape(Rectangle())
            .position(x: x, y: point.y + focusExposureSunOffset)
            // 全局坐标：太阳跟手移动时本地坐标会漂移反馈
            .gesture(DragGesture(minimumDistance: 0,
                                 coordinateSpace: .global)
                .onChanged { value in
                    if focusExposureDragStart == nil {
                        focusExposureDragStart = camera.exposureBias
                    }
                    let start = focusExposureDragStart
                        ?? camera.exposureBias
                    // 上拖变亮、下拖变暗；120pt 走满全程
                    let limits = camera.exposureBiasLimits
                    let span = max(limits.upperBound
                                   - limits.lowerBound, 0.1)
                    let delta = Float(-value.translation.height
                                      / 120) * span
                    camera.setExposureBias(
                        min(max(start + delta, limits.lowerBound),
                            limits.upperBound))
                    focusExposureSunOffset = min(
                        max(value.translation.height, -60), 60)
                }
                .onEnded { _ in
                    focusExposureDragStart = nil
                    withAnimation(.tapSelect) {
                        focusExposureSunOffset = 0
                    }
                    scheduleFocusExposureHide()
                })
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                camera.setExposureBias(0)
                oilyDefaultEVApplied = false
                Haptics.impact(.medium)
                scheduleFocusExposureHide()
            })
            .accessibilityLabel("曝光补偿，上下拖动调整，双击归零")
        }
    }

    /// 光圈面板自动收起（按钮呼出给 6s 慢慢调；
    /// 选档/双击归零都重新计时，调到一半不消失）
    private func scheduleApertureHide(after delay: TimeInterval = 3.5) {
        // 拖动中每帧调用：1 秒内只排一次（隐藏时刻最多提前
        // 不到 1 秒，松手后仍有约 5 秒可调，不影响操作）
        let now = Date().timeIntervalSince1970
        if delay > 4, now - apertureHideBox.lastScheduledAt < 1 {
            return
        }
        apertureHideBox.lastScheduledAt = now
        apertureHideToken += 1
        let token = apertureHideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            if apertureHideToken == token {
                withAnimation(glassSpring) {
                    showAperture = false
                }
            }
        }
    }

    /// 光圈档位（ƒ 值）：16=关，1.4 最强虚化
    private static let apertureStops: [Double] =
        [1.4, 1.8, 2, 2.8, 4, 5.6, 8, 16]

    private func apertureLabel(_ f: Double) -> String {
        if f >= 15.9 { return "关" }
        return f == f.rounded() ? "ƒ/\(Int(f))"
            : String(format: "ƒ/%.1f", f)
    }

    /// 双击光圈面板关闭虚化（ƒ/16 全清晰）
    private func resetAperture() {
        withAnimation(.tapSelect) {
            adj.aperture = 16
            camera.apertureValue = 16
        }
        Haptics.impact(.medium)
        showToast("光圈已关，全清晰")
        scheduleApertureHide()
    }

    /// 胶囊分段选档：点按/横滑都走这里，跨档轻震；
    /// 最右「关」即返回默认（关虚化），已关时再点不重复提示
    private func selectAperture(_ stop: Double) {
        if stop >= 15.9 {
            if adj.aperture < 15.9 {
                resetAperture()
            } else {
                scheduleApertureHide(after: 6)
            }
            return
        }
        if stop != adj.aperture {
            withAnimation(.tapSelect) {
                adj.aperture = stop
                camera.apertureValue = stop
            }
            Haptics.impact(.light)
        }
        scheduleApertureHide(after: 6)
    }

    /// 光圈面板：胶囊分段 ƒ/1.4...ƒ/8/关（Fu 选定样式三，
    /// 替掉别扭的横滑杆小弹窗）。单行胶囊与变焦/模式胶囊
    /// 同高（轨道 48、选中泡 38），选中档落日橙泡；
    /// 点按或横滑选档，最右「关」返回默认，双击面板亦关。
    /// 预览实时虚化（Vision 掩膜），成片真实深度。
    private var apertureOverlay: some View {
        // Fu 反馈整条太长：每段 40→36，八段等宽，
        // 总宽 328→296，数字中心间距仍严格均匀
        let segment: CGFloat = 36
        let pad: CGFloat = 4
        let stops = Self.apertureStops
        let selectedIndex = stops.firstIndex {
            abs($0 - adj.aperture) < 0.01
        } ?? stops.count - 1
        return VStack {
            Spacer()
            ZStack(alignment: .leading) {
                // 选中泡：随档位弹簧滑动，不套玻璃折射文字
                Capsule()
                    .fill(Color.sunset)
                    .frame(width: segment - 2, height: 38)
                    .offset(x: pad + 1 + CGFloat(selectedIndex) * segment)
                HStack(spacing: 0) {
                    ForEach(stops, id: \.self) { stop in
                        Text(stop >= 15.9 ? "关" : apertureLabel(stop)
                                .replacingOccurrences(of: "ƒ/", with: ""))
                            .font(.footnote.weight(.semibold)
                                .monospacedDigit())
                            .foregroundStyle(
                                abs(stop - adj.aperture) < 0.01
                                    ? AppTheme.onAccent
                                    : Color.appPrimaryText)
                            .frame(width: segment, height: 48)
                            .contentShape(Rectangle())
                            .accessibilityLabel(stop >= 15.9
                                ? "关，返回默认全清晰"
                                : "光圈\(apertureLabel(stop))")
                            .accessibilityAddTraits(
                                abs(stop - adj.aperture) < 0.01
                                    ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.horizontal, pad)
            }
            .frame(width: segment * CGFloat(stops.count) + pad * 2,
                   height: 48)
            .liquidGlassSurface(cornerRadius: 24, interactive: true)
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let index = min(max(Int(
                            (drag.location.x - pad) / segment), 0),
                            stops.count - 1)
                        selectAperture(stops[index])
                    })
            .padding(.bottom, 79) // 与下方控件统一留 11pt 空隙（续批七十三）
            .accessibilityElement(children: .contain)
            .accessibilityHint("光圈胶囊分段，左大光圈虚化强，右关返回默认，双击关闭")
        }
        .simultaneousGesture(
            TapGesture(count: 2).onEnded { resetAperture() })
    }

    /// 变焦胶囊 .5 / 1× / 2 / 5（按设备镜头：无超广角不显示 .5，前置只有 1×）
    @ViewBuilder private var zoomCapsule: some View {
        if camera.position == .front {
            // 前置不用 1× 胶囊：扩/收视野+旋转取景框双钮在取景内
            EmptyView()
        } else {
            // 微距图标已移顶栏闪光与 HDR 中间（Fu 2026-12-31），
            // 变焦胶囊单独居中，不再左侧挂花朵钮
            backZoomCapsule
        }
    }

    private var backZoomCapsule: some View {
        // 可拖液态选择器（Fu 红圈：按道理都可以拖动）：
        // thumb 染色玻璃跟手横移，跨档轻震+即时切倍率，
        // 松手吸附最近档；点按任意档同样生效（minimumDistance 0）
        let stops: [CGFloat] = camera.hasUltraWide ? [0.5, 1, 2, 5] : [1, 2, 5]
        // 续批四十七方案1：轨道高 48、单一 thumb 高 40（上下各 4 呼吸边）
        // 档距拉开+气泡椭圆（续批六十八）：旧版档宽 42
        // 间距 2、气泡 42×40 近正圆；现档宽 46、间距 8
        // （同底部导航段间距观感），气泡约 52×38 椭圆，
        // 不与模式气泡同长
        let item: CGFloat = 52 * capsuleScale
        let trackHeight: CGFloat = 48 * capsuleScale
        let thumbHeight: CGFloat = 40 * capsuleScale
        let spacing: CGFloat = 8, pad: CGFloat = 8
        let step = item + spacing
        let width = item * CGFloat(stops.count) + spacing * CGFloat(stops.count - 1) + pad * 2
        let centers = stops.indices.map { pad + item / 2 + CGFloat($0) * step }
        // 未拖时 thumb 按当前倍率对数插值（捏合连续变焦也跟随）
        let restX: CGFloat = {
            let z = min(max(camera.zoom, stops.first ?? 1), stops.last ?? 5)
            for i in 1..<stops.count where z <= stops[i] {
                let t = CGFloat((log(Double(z)) - log(Double(stops[i - 1]))) / (log(Double(stops[i])) - log(Double(stops[i - 1]))))
                return centers[i - 1] + (centers[i] - centers[i - 1]) * t
            }
            return centers.last ?? pad + item / 2
        }()
        let activeIndex = zoomDragIndex
            ?? stops.indices.min(by: { abs(stops[$0] - camera.zoom) < abs(stops[$1] - camera.zoom) }) ?? 0
        // 气泡宽封顶：大字号 capsuleScale 放大时拉伸后仍不越轨道缘
        let bubbleWidth = min(item + 6, (pad + item / 2) * 2 / 1.10)
        return ZStack(alignment: .leading) {
            // 轨道半透明实色不套玻璃（续批六十三）：气泡是
            // 唯一玻璃层，防轨道+气泡双高光/融合糊边
            Capsule().fill(AppTheme.trackBacking)
                .overlay(Capsule().strokeBorder(
                    AppTheme.trackStroke, lineWidth: 1))
                .frame(width: width, height: trackHeight)
            // 透镜文字：玻璃在下只折射背景，放大副本裁进
            // 气泡内，上下边缘不透字（LiquidLensText）
            LiquidLensText(width: width, height: trackHeight,
                           bubbleWidth: bubbleWidth,
                           bubbleHeight: 38 * capsuleScale,
                           centerX: zoomDragX ?? restX,
                           dragging: zoomDragging, stretchX: 1.26) {
            HStack(spacing: spacing) {
                ForEach(Array(stops.enumerated()), id: \.offset) { i, stop in
                    Text(stop == 0.5 ? ".5" : stop == 1 ? "1×" : "\(Int(stop))")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(i == activeIndex ? Color.sunset : AppTheme.trackText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(width: item, height: thumbHeight)
                }
            }
            .padding(.horizontal, pad)
            .frame(width: width, height: trackHeight)
            }
        }
        .frame(width: width, height: trackHeight)
        .contentShape(Capsule())
        // 高优先级+局部坐标：防外层抽屉/滑动手势抢走横拖（续批三十一）
        .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { v in
                guard camera.state == .running else { return }
                if !zoomDragging { zoomDragging = true }
                let x = min(max(v.location.x, centers.first ?? 0), centers.last ?? width)
                // 首次按下 thumb 微胀到位，拖动中跟手无动画
                if zoomDragX == nil {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.90)) {
                        zoomDragX = x
                    }
                } else {
                    var tx = Transaction(); tx.disablesAnimations = true
                    withTransaction(tx) { zoomDragX = x }
                }
                let idx = centers.indices.min(by: { abs(centers[$0] - x) < abs(centers[$1] - x) }) ?? 0
                if idx != zoomDragIndex {
                    zoomDragIndex = idx
                    Haptics.impact(.light)
                    camera.setDisplayZoom(stops[idx])
                }
            }
            .onEnded { v in
                // 松手按最终落点兜底吸附：极快划过/边缘抬起时
                // onChanged 可能漏最后一档，以落点为准补切倍率
                if camera.state == .running {
                    let x = min(max(v.location.x, centers.first ?? 0), centers.last ?? width)
                    let idx = centers.indices.min(by: { abs(centers[$0] - x) < abs(centers[$1] - x) }) ?? 0
                    if idx != zoomDragIndex {
                        Haptics.impact(.light)
                        camera.setDisplayZoom(stops[idx])
                    }
                }
                // 松手高阻尼弹簧吸附回目标档、微胀回正
                withAnimation(.spring(response: 0.30, dampingFraction: 0.90)) {
                    zoomDragX = nil; zoomDragIndex = nil; zoomDragging = false
                }
            })
        .disabled(camera.state != .running)
        .opacity(camera.state == .running ? 1 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("变焦选择器，可拖动或点按")
        .accessibilityValue("\(camera.zoom) 倍")
    }

    // MARK: 底部（曝光补偿 / 大快门 / 六点面板 + 相册 / 模式胶囊 / 翻转）

    private var bottomControls: some View {
        // 底部 Dock 大玻璃面：快门行+模式行整块 regular
        // 玻璃（快门本体仍原生环不套玻璃），选中模式/
        // 变焦染色玻璃在容器内形变（续批二十四）
        VStack(spacing: 8) {
            shutterRow
            modeRow
        }
        .padding(.top, 4).padding(.bottom, 6)
    }

    private var shutterRow: some View {
        HStack {
            // 光圈钮只在照片档（Fu：曝光按钮改回光圈，曝光
            // 三杆面板删）。点按呼出/收起光圈胶囊；开虚化时
            // 显示 ƒ 值并变落日橙。Live/视频占位保快门居中。
            if captureMode != .photo {
                Color.clear.frame(width: 56, height: 56)
            } else {
            Button {
                withAnimation(glassSpring) {
                    showFilmDrawer = false
                    showControlPanel = false
                    topMenu = nil
                    showAperture.toggle()
                }
                if showAperture { scheduleApertureHide(after: 6) }
                Haptics.impact(.light)
            } label: {
                // 光圈钮：关时 ƒ 图标，开时 ƒ 值
                Group {
                    if adj.aperture < 15.9 {
                        Text(apertureLabel(adj.aperture))
                            .font(.system(size: 16, weight: .bold)
                                .monospacedDigit())
                    } else {
                        Image(systemName: "camera.aperture")
                            .font(.system(size: 21, weight: .semibold))
                    }
                }
                .foregroundStyle(showAperture || adj.aperture < 15.9
                                 ? .black : Color.appPrimaryText)
                .frame(width: 56, height: 56, alignment: .center)
                .liquidGlass(cornerRadius: 999, interactive: true,
                             tint: showAperture || adj.aperture < 15.9
                                 ? Color.sunset : nil)
            }
            .disabled(camera.state != .running)
            .opacity(camera.state == .running ? 1 : 0.45)
            // 光圈钮双击一键返回默认关虚化（此前只有面板
            // 空白双击，钮上标注双击关闭却没挂手势）
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                if adj.aperture < 15.9 { resetAperture() }
            })
            .accessibilityLabel("光圈调节，点开胶囊分段，双击关闭")
            }

            Spacer()
            // 大快门：照片=白圆，视频=红圆录制键（录制中变方块）
            Button {
                // 与相机控制键共用 fireShutter（松手触发；
                // 按下动效/震动由下方 PressReporting 保留，
                // 震动 touch down 触发，松手不再重复震）
                fireShutter()
            } label: {
                // 原生式快门：完整外圈环 + 内圆，不用液态玻璃（会缺一块/变形）
                ZStack {
                    Circle().strokeBorder(Color.appPrimaryText, lineWidth: 4)
                        .frame(width: 76, height: 76)
                    if captureMode == .video {
                        if camera.isRecording {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(.red).frame(width: 32, height: 32)
                        } else {
                            Circle().fill(.red).frame(width: 64, height: 64)
                        }
                    } else if captureMode == .live {
                        // Live 橙圈快门（Fu 构思）：点按即拍 Live 动图
                        Circle().fill(Color.sunset).frame(width: 64, height: 64)
                            .scaleEffect(shutterPressed ? 0.88 : 1)
                            .offset(y: shutterPressed ? 2 : 0)
                    } else {
                        Circle().fill(.white).frame(width: 64, height: 64)
                    }
                }
                .frame(width: 76, height: 76, alignment: .center) // 续批七十：与外环同径同心
                .scaleEffect(shutterPressed && captureMode != .live ? 0.92 : 1)
                .animation(.spring(response: 0.18,
                                   dampingFraction: 0.7),
                           value: shutterPressed)
                .contentShape(Circle())
            }
            // 续批四十九：拍摄中不禁用/不变灰快门，高频点按
            // 由 capturePhoto 的 isCapturing 守卫吞掉，不重配
            .disabled(camera.state != .running
                      || camera.isSwitchingResolution)
            .opacity(camera.state == .running ? 1 : 0.45)
            .accessibilityLabel(captureMode == .video
                                ? (camera.isRecording ? "停止录制" : "开始录制")
                                : captureMode == .live
                                ? "Live 快门，点按拍 Live 动图" : "快门")
            .buttonStyle(PressReportingButtonStyle { pressed in
                // 续批四十九：照片/视频 touch down 即下沉+震动
                if captureMode != .live {
                    shutterPressed = pressed
                    if pressed { Haptics.impact(.medium) }
                    return
                }
                shutterPressed = pressed
                // Live 震动走 PressReporting 按下回调
                // （爸爸反馈仍无震）：与照片震动同一条
                // 已验证路径；旧 simultaneous DragGesture
                // 挂 Button 上被按钮手势吞掉、按下不触发。
                // captureLivePhoto 入口再发一次由防抖合并
                if pressed { Haptics.livePress() }
            })
            Spacer()
            // 六点按钮：胶片/质感面板。视频模式原始录制不套滤镜，隐藏此钮占位
            if captureMode == .video {
                Color.clear.frame(width: 56, height: 56)
                    .transition(.opacity)
            } else {
                Button {
                    if !showControlPanel {
                        drawerSnapshot = FixedSample.primary == nil ? camera.snapshotFrame() : nil
                        drawerSnapshotToken += 1
                        prewarmStyleThumbnails()
                    }
                    withAnimation(glassSpring) {
                        showFilmDrawer = false
                        topMenu = nil
                        showAperture = false
                        // 每次点开六点先紧凑态（续批六十八）：
                        // 胶片紧凑只有机型+预览，上拖展开详细调节
                        if !showControlPanel { controlExpanded = false }
                        showControlPanel.toggle()
                    }
                    Haptics.impact(.light)
                } label: {
                    // 六个点横向两行三列（Fu 2026-12-27）
                    VStack(spacing: 5) {
                        ForEach(0..<2, id: \.self) { _ in
                            HStack(spacing: 5) {
                                ForEach(0..<3, id: \.self) { _ in
                                    Circle().frame(width: 6, height: 6)
                                }
                            }
                        }
                    }
                    .foregroundStyle(showControlPanel ? .black
                                     : adj.texture != .standard
                                     ? Color.sunset : Color.appPrimaryText)
                    .frame(width: 56, height: 56, alignment: .center)
                    .liquidGlass(cornerRadius: 999, interactive: true,
                                 tint: showControlPanel ? Color.sunset : nil)
                    .glassMorphID(showControlPanel ? nil : "controlPanel",
                                  in: glassNamespace)
                }
                .accessibilityLabel("相机模拟与质感")
                .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 34)
        // 模式切换：快门内圆（白/红/方块）与六点钮平滑过渡
        .animation(glassSpring, value: captureMode)
        .animation(glassSpring, value: camera.isRecording)
    }

    private var modeRow: some View {
        HStack(spacing: 14) {
            // 相册缩略图圆钮：进 App 自带相册（网格选图 -> 编辑页调整）
            Button {
                withAnimation(.pageSpring) { showAlbum = true }
                Haptics.impact(.light)
            } label: {
                Group {
                    if let lastThumbnail {
                        Image(uiImage: lastThumbnail)
                            .resizable().scaledToFill()
                            .id(ObjectIdentifier(lastThumbnail))
                            .transition(.opacity)
                    } else {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Color.appPrimaryText)
                            .frame(width: 56, height: 56, alignment: .center)
                            .liquidGlass(cornerRadius: 999, interactive: true)
                    }
                }
                .frame(width: 56, height: 56, alignment: .center)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.appPrimaryText.opacity(0.35), lineWidth: 1))
            }
            .accessibilityLabel("相册")

            // 模式胶囊：视频 / 照片 / Live（可拖液态选择器，
            // Fu 红圈：thumb 跟手、跨档轻震、松手吸附并切换，
            // 点按同样切换；录制/合成中拖到别档松手明示拦截）
            modeCapsule

            // 翻转摄像头圆钮
            Button {
                camera.switchCamera()
                Haptics.impact(.light)
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                    .frame(width: 56, height: 56, alignment: .center)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            .disabled(camera.isCapturing)
            .opacity(camera.isCapturing ? 0.35 : 1)
            .accessibilityLabel("翻转摄像头")
        }
        .padding(.horizontal, 22)
    }

    private var modeCapsule: some View {
        let modes = CaptureMode.allCases
        let item: CGFloat = 70 * capsuleScale
        let height: CGFloat = 40 * capsuleScale
        let spacing: CGFloat = 2, pad: CGFloat = 4
        let step = item + spacing
        let width = item * CGFloat(modes.count) + spacing * CGFloat(modes.count - 1) + pad * 2
        let centers = modes.indices.map { pad + item / 2 + CGFloat($0) * step }
        let current = modes.firstIndex(of: captureMode) ?? 1
        let activeIndex = modeDragIndex ?? current
        let isLocked = camera.isRecording || camera.isLiveSynthesizing
        let bubbleWidth = min(item, (pad + item / 2) * 2 / 1.12)
        return ZStack(alignment: .leading) {
            // 轨道半透明实色不套玻璃（续批六十三）：气泡是
            // 唯一玻璃层，防双高光；锁定态整胶囊降透明度
            Capsule().fill(AppTheme.trackBacking)
                .overlay(Capsule().strokeBorder(
                    AppTheme.trackStroke, lineWidth: 1))
                .frame(width: width, height: height + pad * 2)
            // 透镜文字：玻璃在下只折射背景，放大副本裁进
            // 气泡内，上下边缘不透字（LiquidLensText）
            LiquidLensText(width: width, height: height + pad * 2,
                           bubbleWidth: bubbleWidth,
                           bubbleHeight: 38 * capsuleScale,
                           centerX: modeDragX ?? centers[current],
                           dragging: modeDragging, stretchX: 1.24) {
            HStack(spacing: spacing) {
                ForEach(Array(modes.enumerated()), id: \.offset) { i, mode in
                    Text(mode.rawValue)
                        .font(.subheadline.bold())
                        .foregroundStyle(i == activeIndex
                                         ? Color.sunset : AppTheme.trackText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(width: item, height: height)
                }
            }
            .padding(pad)
            }
        }
        .frame(width: width, height: height + pad * 2)
        .opacity(isLocked ? 0.65 : 1)
        .contentShape(Capsule())
        // 高优先级+局部坐标：防外层手势抢走横拖（续批三十一）
        .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { v in
                if !modeDragging { modeDragging = true }
                let x = min(max(v.location.x, centers.first ?? 0), centers.last ?? width)
                // 首次按下 thumb 微胀到位，拖动中跟手无动画
                if modeDragX == nil {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.90)) {
                        modeDragX = x
                    }
                } else {
                    var tx = Transaction(); tx.disablesAnimations = true
                    withTransaction(tx) { modeDragX = x }
                }
                let idx = centers.indices.min(by: { abs(centers[$0] - x) < abs(centers[$1] - x) }) ?? current
                if idx != modeDragIndex {
                    modeDragIndex = idx
                    Haptics.impact(.light)
                }
            }
            .onEnded { v in
                // 松手按最终落点兜底算档（极快划过/边缘抬起时
                // modeDragIndex 可能滞后），弹簧吸附再切模式
                let x = min(max(v.location.x, centers.first ?? 0), centers.last ?? width)
                let idx = centers.indices.min(by: { abs(centers[$0] - x) < abs(centers[$1] - x) }) ?? current
                withAnimation(.spring(response: 0.30, dampingFraction: 0.90)) {
                    modeDragX = nil; modeDragIndex = nil; modeDragging = false
                }
                // 松手吸附后才切管线（拖动中不反复重配会话）；
                // 录制/合成拦截与提示走 switchMode 原逻辑
                if modes.indices.contains(idx), modes[idx] != captureMode {
                    if isLocked {
                        showToast(camera.isRecording ? "录制中，先停止录制再切换" : "Live拍摄中，请稍候再切换")
                    } else { switchMode(modes[idx]) }
                }
            })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("拍摄模式选择器，可拖动或点按")
        .accessibilityValue(captureMode.rawValue)
    }

    private func switchMode(_ mode: CaptureMode) {
        guard mode != captureMode else { return }
        guard !camera.isRecording, !camera.isLiveSynthesizing else {
            showToast(camera.isRecording ? "录制中，先停止录制再切换" : "Live拍摄中，请稍候再切换")
            return
        }
        cancelCountdown()   // 切模式取消未完成的定时，视频不生效
        // 切模式清对焦框/小太阳/看原图残留（续批四十九）
        aeAfLockTask?.cancel(); aeAfLockTask = nil
        focusPoint = nil
        showFocusExposure = false
        holdOriginal = false
        shutterPressed = false
        Haptics.impact(.light)
        withAnimation(glassSpring) {
            captureMode = mode
            showFilmDrawer = false
            showControlPanel = false
            topMenu = nil
            showAperture = false
        }
        camera.setLiveFilter(stock: stock, adj: adj, cubeLUT: cubeLUT)
        // 状态收口：三档互斥一次到位。setLiveMode(true) 内部
        // setPipelineMode(video:true, live:true)，live 标记即
        // 清除纯视频状态（纯视频判定恒 isVideoMode && !isLiveMode）；
        // 不先调 setVideoMode(false) 再开 Live，避免会话连拆连装
        // 两次重配（闪退面）。录制/合成已在上方守卫拦截。
        switch mode {
        case .video: camera.setVideoMode(true)   // 纯视频，清 Live 标记
        case .live: camera.setLiveMode(true)     // Live 管线，清纯视频状态
        case .photo: camera.setVideoMode(false)  // 照片，两标记全清
        }
    }

    private var placeholder: some View {
        ZStack {
            Color.black.opacity(0.55)
            VStack(spacing: 14) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 52, weight: .medium))
                    .foregroundStyle(Color.appPrimaryText.opacity(0.85))
                Text(statusText)
                    .font(.subheadline).foregroundStyle(Color.appPrimaryText.opacity(0.8))
                    .multilineTextAlignment(.center).padding(.horizontal, 30)
                if camera.state == .denied {
                    Button("去系统设置开启相机") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                } else if case .failed = camera.state {
                    Button("重试") {
                        camera.errorMessage = nil
                        camera.start()
                    }
                    .font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                    .padding(.horizontal, 24).padding(.vertical, 10)
                    .liquidGlass(cornerRadius: 999, interactive: true)
                } else {
                    ProgressView().tint(Color.appPrimaryText)
                }
            }
            .padding(28)
            .liquidGlassSurface(cornerRadius: GlassRadius.large)
            .padding(36)
        }
    }

    private var statusText: String {
        switch camera.state {
        case .idle, .configuring: return "相机启动中…"
        case .requestingPermission: return "等待相机授权…"
        case .running: return ""
        case .denied: return "相机权限未开启"
        case .failed(let reason): return "相机启动失败：\(reason)"
        }
    }

    // MARK: 风格选择（原生式：取消/完成、缩略图条、自定义调色板、底部图标栏）

    private func openFilmDrawer(palette: Bool = false) {
        // 打开时抓一帧取景画面生成各风格实时缩略图，
        // 并预热/刷新缩略图缓存，首次打开也不空白
        drawerSnapshot = FixedSample.primary == nil ? camera.snapshotFrame() : nil
        drawerSnapshotToken += 1
        prewarmStyleThumbnails()
        drawerShowsPalette = palette
        withAnimation(glassSpring) {
            showControlPanel = false
            topMenu = nil
            showAperture = false
            showFilmDrawer = true
        }
    }

    private func closeFilmDrawer() {
        withAnimation(glassSpring) {
            showFilmDrawer = false
        }
    }

    private var filmDrawer: some View {
        VStack {
            Spacer(minLength: 64)
            ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                // 下滑关闭只绑抓手+顶栏区（续批三十二），
                // 抽屉内滚动看风格不再误触发收起
                VStack(spacing: 14) {
                    Capsule().fill(AppTheme.fill.opacity(0.35)).frame(width: 44, height: 5)
                    AnyView(filmDrawerHeader)
                }
                .contentShape(Rectangle())
                .simultaneousGesture(swipeDownToDismiss {
                    if drawerShowsPalette {
                        withAnimation(glassSpring) { drawerShowsPalette = false }
                    } else { closeFilmDrawer() }
                })
                AnyView(filmDrawerContent)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 18)
            }
            .frame(maxHeight: 640)
            .liquidGlassSurface(cornerRadius: GlassRadius.large)
            .shadow(color: .black.opacity(0.16), radius: 10, y: 5)
            .glassMorphID("filmDrawer", in: glassNamespace)
            .padding(.horizontal, 10).padding(.bottom, 8)
        }
        // 透明拦截层：点外关闭保留，不再全屏灰蒙
        .background(Color.clear.ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { closeFilmDrawer() })
    }

    private var filmDrawerHeader: some View {
        // 顶栏：取消（玻璃胶囊）/ 风格 / 完成（黄色胶囊）
        HStack {
            Button {
                if drawerShowsPalette {
                    withAnimation(glassSpring) {
                        drawerShowsPalette = false
                    }
                } else {
                    closeFilmDrawer()
                }
            } label: {
                Text("取消").font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            Spacer()
            Text(drawerShowsPalette ? "自定义" : "相机")
                .font(.headline).foregroundStyle(Color.appPrimaryText.opacity(0.85))
            Spacer()
            Button {
                closeFilmDrawer()
                showToast("\(stock.cameraName) · \(stock.name)")
            } label: {
                Text("完成").font(.subheadline.bold()).foregroundStyle(AppTheme.onAccent)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
            }
        }
    }

    @ViewBuilder private var filmDrawerContent: some View {
        if adj.originalMode {
            Text("\(currentLookName)预设中：相机模拟不生效，切胶片预设后恢复")
                .font(.subheadline).foregroundStyle(Color.sunset)
                .padding(.vertical, 24)
                .transition(.opacity)
        } else if drawerShowsPalette {
            // 自定义二维调色板，取景实时预览
            PalettePadView(adj: $adj).equatable()
                .transition(.contentRise)
        } else {
            VStack(spacing: 14) {
                StyleThumbnailStrip(
                    stock: $stock, adj: adj, cubeCache: cubeCache,
                    baseImage: drawerSnapshot, refreshToken: drawerSnapshotToken,
                    onCustomize: {
                        withAnimation(glassSpring) {
                            drawerShowsPalette = true
                        }
                    },
                    precache: true).equatable()
                // 模拟强度：拖动时取景预览实时变化
                HStack(spacing: 12) {
                    Text("模拟强度").font(.subheadline).foregroundStyle(Color.appPrimaryText)
                        .frame(width: 76, alignment: .leading)
                    GuardedSlider(value: $adj.strength, range: 0...1, tint: Color.appPrimaryText)
                    Text("\(Int((adj.strength * 100).rounded()))")
                        .font(.caption.monospacedDigit()).foregroundStyle(Color.appPrimaryText.opacity(0.75))
                        .frame(width: 36, alignment: .trailing)
                }
            }
            .transition(.contentRise)
        }
    }

    // MARK: 六点面板（原生/油润/胶片预设；胶片紧凑机型+预览，上拉详细调节）

    private func closeControlPanel() {
        withAnimation(glassSpring) {
            showControlPanel = false
            controlExpanded = false
            controlShowsPalette = false
            paletteBackup = nil
        }
    }

    /// 展开态下拉收回判定（续批七十三）：与关闭拆阈值，
    /// 收回只需明确下拉 52pt 或带甩动的 36pt；关闭仍走
    /// isDeliberatePanelDismiss 的 110/64，轻滑不误关。
    private func isDeliberatePanelCollapse(_ value: DragGesture.Value) -> Bool {
        let dy = value.translation.height
        let dx = abs(value.translation.width)
        guard dy > 0, dy > dx * 1.2 else { return false }
        let predicted = value.predictedEndTranslation.height
        return dy > 52 || (dy > 36 && predicted > dy + 80)
    }

    /// 六点面板下拉关闭判定（续批七十二）：只认足够距离
    /// 的明确下拉，或带明显甩动速度的下拉；轻滑、横滑
    /// 占主导一律不关。点面板外不关，关闭只走下拉/X。
    private func isDeliberatePanelDismiss(_ value: DragGesture.Value) -> Bool {
        let dy = value.translation.height
        let dx = abs(value.translation.width)
        guard dy > 0, dy > dx * 1.2 else { return false }
        // predictedEndTranslation 含松手速度外推：
        // 慢拖要过 110pt；甩动（外推明显超出实际行程）
        // 实际行程过 64pt 即可，轻滑两者都够不到
        let predicted = value.predictedEndTranslation.height
        return dy > 110 || (dy > 64 && predicted > dy + 120)
    }

    private var controlPanel: some View {
        VStack {
            Spacer(minLength: 64)
            // 原生/油润与胶片紧凑态按内容高度收紧，不撑
            // 满整屏留空玻璃（续批七十一：紧凑只有机型+
            // 预览，框随之变小）；胶片展开态才滚动。
            // 切换预设/展开时高度随内容弹簧动画伸缩。
            Group {
                if adj.originalMode || !controlExpanded || controlShowsPalette {
                    AnyView(controlPanelContent)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                } else {
                    ScrollView(showsIndicators: false) {
                        AnyView(controlPanelContent)
                    }
                    .frame(maxHeight: 640)
                    .transition(.opacity)
                }
            }
            .liquidGlassSurface(cornerRadius: GlassRadius.large)
            .shadow(color: .black.opacity(0.16), radius: 10, y: 5)
            .glassMorphID("controlPanel", in: glassNamespace)
            // 预设切换时面板高度/内容平滑过渡（原生/油润 <-> 胶片）
            .animation(glassSpring, value: adj.originalMode)
            .animation(.tapSelect, value: controlExpanded)
            .padding(.horizontal, 10).padding(.bottom, 8)
            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
                guard !controlShowsPalette else { return }
                // 紧凑态上拉展开全部调节；展开态滚动优先，
                // 只在把手下拉收回紧凑（续批六十八）。
                // 关闭（续批七十二）：紧凑态明确下拉才关，
                // 轻滑不关；展开态下拉只收回不直接关
                if !adj.originalMode && !controlExpanded
                    && value.translation.height < -60
                    && -value.translation.height
                        > abs(value.translation.width) * 1.2 {
                    withAnimation(glassSpring) { controlExpanded = true }
                } else if !controlExpanded
                    && Date().timeIntervalSince(panelCollapsedAt) > 0.8
                    && isDeliberatePanelDismiss(value) {
                    closeControlPanel()
                }
            })
        }
        // 透明拦截层只拦背后取景点按，不压暗全屏
        // （关闭只走明确下拉或 X 按钮；爸爸：只突出面板）
        .background(Color.clear.ignoresSafeArea()
            .contentShape(Rectangle()))
    }

    /// 六点面板内容（原生/油润按内容高、胶片放进滚动区共用一份）
    private var controlPanelContent: some View {
        VStack(spacing: 10) {
                // 拖拽把手：上拉展开详细调节，下拉收回紧凑/关闭
                Capsule().fill(AppTheme.fill.opacity(0.35)).frame(width: 44, height: 5)
                    .frame(maxWidth: .infinity).frame(height: 30)
                    .contentShape(Rectangle())
                    .highPriorityGesture(DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            // 展开态下拉过收回阈值即收回不等松手
                            // （续批七十三灵敏化），闩锁防连关
                            guard controlExpanded, !controlShowsPalette,
                                  !panelCollapseLatched,
                                  isDeliberatePanelCollapse(value)
                            else { return }
                            panelCollapseLatched = true
                            panelCollapsedAt = Date()
                            withAnimation(glassSpring) {
                                controlExpanded = false
                            }
                            Haptics.impact(.light)
                        }
                        .onEnded { value in
                            defer { panelCollapseLatched = false }
                            guard !controlShowsPalette else { return }
                            if value.translation.height < -40
                                && -value.translation.height
                                    > abs(value.translation.width) * 1.2 {
                                withAnimation(glassSpring) {
                                    controlExpanded = true
                                }
                            } else if controlExpanded
                                        && isDeliberatePanelCollapse(value) {
                                panelCollapsedAt = Date()
                                withAnimation(glassSpring) {
                                    controlExpanded = false
                                }
                            } else if !controlExpanded
                                        && Date().timeIntervalSince(panelCollapsedAt) > 0.8
                                        && isDeliberatePanelDismiss(value) {
                                closeControlPanel()
                            }
                        })
                    .accessibilityLabel(controlExpanded ? "下拉收回" : "上拉展开全部调节")

                // 一键预设（六点菜单顶部一行三等宽）：原生/油润/胶片
                AnyView(presetRow)

                // 页签行（标题/样片/关闭）
                AnyView(controlPanelHeader)

                if controlShowsPalette && !adj.originalMode {
                    // 自定义内嵌紧凑面板（续批七十三）：不展开
                    // 大空面板；取消恢复进入前调色板值并回
                    // 紧凑小面板，完成保留并回紧凑小面板
                    AnyView(controlPaletteBody)
                        .transition(.contentRise)
                } else if adj.originalMode {
                    // 原生/油润预设只留最少项（锐化），防抖/HDR/Live/
                    // 像素/画幅都在主界面顶部调整，不重复堆选项
                    AnyView(originalPanel)
                        .transition(.contentRise)
                } else {
                    // 机型栏在最上，先选机型再看预览/调参数
                    AnyView(cameraStripSection)
                    // 紧凑态（续批七十一，Fu 定）：点击胶片
                    // 只有机型+风格预览（含「自定义」），
                    // 不堆调节；预览展开态也只出现这一份，
                    // 不再上下重复两条风格条。
                    AnyView(compactFilmBody)
                    if controlExpanded {
                        // 上拖展开：详细调节同页接在预览下方
                        // （强度/质感/画质/画幅/导入），
                        // 外层滚动，下拉把手收回紧凑
                        AnyView(controlPanelBody)
                            .transition(.contentRise)
                    }
                }

                if !controlExpanded && !adj.originalMode && !controlShowsPalette {
                    Text("上拉展开全部调节")
                        .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.45))
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 12)
    }

    /// 一键预设当前态：原生=原片+锐化+HDR，油润=原片+无锐化+HDR，
    /// 胶片=原片关（恢复上次模拟风格，stock 不动）
    private var activePreset: String? {
        if !adj.originalMode { return "胶片" }
        guard camera.hdrEnabled else { return nil }
        return adj.sharpeningEnabled ? "原生" : "油润"
    }

    /// 当前实际影调名（格式脚注/提示共用）：原生/油润按预设，
    /// 胶片按当前相机 · 风格；HDR 关时原片仍按锐化分原生/油润
    private var currentLookName: String {
        if adj.originalMode {
            return adj.sharpeningEnabled ? "原生" : "油润"
        }
        return "\(stock.cameraName) · \(stock.name)"
    }

    private var presetRow: some View {
        HStack(spacing: 8) {
            presetButton("原生", icon: "sun.max.fill")
            presetButton("油润", icon: "drop.fill")
            presetButton("胶片", icon: "film")
        }
    }

    private func presetButton(_ title: String, icon: String) -> some View {
        let selected = activePreset == title
        return Button {
            applyPreset(title)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold))
                Text(title).font(.subheadline.bold())
            }
            .foregroundStyle(selected ? AppTheme.onAccent : Color.appPrimaryText)
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .liquidGlass(cornerRadius: 999, interactive: true,
                                        tint: selected ? Color.sunset : nil)
            .glassMorphID(selected ? "selectedPreset" : nil, in: glassNamespace)
            .contentShape(Capsule())
            .scaleEffect(selected ? 1.03 : 1)
        }
        .animation(.tapSelect, value: selected)
        .accessibilityLabel("预设 \(title)")
        .accessibilityValue(selected ? "当前" : "")
    }

    /// 点按预设即生效：只写 adj/camera 现有状态，同步走现有 onChange
    /// （originalMode/sharpeningEnabled -> setOriginalMode，hdrEnabled -> 偏好回写）
    /// 离开油润时只还原预设自动写入的 -0.3（发布值仍约
    /// -0.3 或尚未发布到位的约 0）；用户手调过的曝光保留
    private func restoreOilyDefaultEV() {
        if oilyDefaultEVApplied,
           (abs(camera.exposureBias + 0.3) < 0.05
            || abs(camera.exposureBias) < 0.01) {
            camera.setExposureBias(0)
        }
        oilyDefaultEVApplied = false
    }

    private func applyPreset(_ title: String) {
        var oilyEVNote = ""
        controlShowsPalette = false
        paletteBackup = nil
        withAnimation(.tapSelect) {
            switch title {
            case "原生":
                // 原生与油润明确分开：锐化开、成片记「原生」
                // 切回原生显式清胶片残留 adj（续批五十七）
                restoreOilyDefaultEV()
                adj.clearFilmResidue()
                adj.sharpeningEnabled = true
                adj.originalMode = true
                camera.hdrEnabled = true
                controlExpanded = false
            case "油润":
                // 油润直出（续批三十）：48MP + 无 LUT/无滤镜旁路
                // （originalMode 在 FilmProcessor 整段跳过模拟/质感）
                // + 无锐化（采集恒 .quality 保融合画质，成片后处理
                // 轻去锐化压边缘峰；降采集档曾致画质差一截不回退）。
                // 切入清后期曝光残留，状态与胶片隔离，成片记
                // 「油润直出」。曝光默认微降 -0.3 保高光：只在
                // 当前曝光为 0（未手调）时写入，用户调过的保留。
                adj.clearFilmResidue()
                adj.sharpeningEnabled = false
                adj.originalMode = true
                adj.exposure = 0
                camera.hdrEnabled = true
                controlExpanded = false
                // -0.3EV 由 CameraManager 油润预设统一叠加下发，
                // 这里不再写用户曝光值，避免双重 -0.6
                oilyDefaultEVApplied = false
                oilyEVNote = "，曝光微降"
                if camera.availableMaxMP + 6 >= 48 {
                    camera.setResolution(.mp48)
                }
            default:   // 胶片：恢复上次模拟风格，锐化默认关（油润）
                restoreOilyDefaultEV()
                // 从原生/油润切回：颗粒/暗角残留已被清零，
                // 按当前机型默认重新写入；已在胶片内重复点
                // 不重置，保留用户滑杆（关了就是关了）
                if adj.originalMode { adj.applyStockDefaults(stock) }
                adj.originalMode = false
                // 强度回该款默认（续批五十七）：原生/油润
                // 清残留后 strength=0，切胶片不带零强度
                if adj.strength <= 0.001 {
                    adj.strength = stock.defaultStrength
                }
                // 切到胶片强制默认关锐化；之后仍可在展开画质手动开，
                // 下次再点胶片预设会再次回到默认关
                adj.sharpeningEnabled = false
                controlExpanded = false // 切胶片先紧凑（续批六十八）
            }
        }
        Haptics.impact(.medium)
        showToast(title == "胶片"
                  ? "胶片：\(stock.cameraName) · \(stock.name)，无锐化"
                  : title == "原生" ? "原生：锐化开，HDR 开"
                  : "油润：48MP 无滤镜直出，无锐化，HDR 开\(oilyEVNote)")
    }

    /// 页签行：当前预设标题 + 样片 + 关闭。原生/油润/胶片三预设下
    /// 都不出现原片开关/按钮（Fu 2026-12-27）：切换只走上方三预设，
    /// 胶片里也不要原片开关。
    private var controlPanelHeader: some View {
        HStack(spacing: 8) {
            Text(adj.originalMode
                 ? (adj.sharpeningEnabled ? "原生" : "油润")
                 : "胶片 · 质感")
                .font(.headline).foregroundStyle(Color.appPrimaryText)
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                .id(currentLookName)
                .transition(.opacity)
                .animation(.tapSelect, value: currentLookName)

            Spacer(minLength: 0)

            // 「风格」按钮已删（续批四十，Fu：多余）：
            // 六点面板内已有相机条+风格条，抽屉只保留
            // 自定义调色板入口（风格条「自定义」呼出）

            // 样片：三预设对应全（原生/油润/胶片当前相机当前风格，
            // 胶片全部风格可达），打开即对应当前预设
            Button {
                Haptics.impact(.light)
                withAnimation(.pageSpring) { showSampleSheet = true }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 16, weight: .semibold))
                    Text("样片").font(.subheadline.bold())
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                .foregroundStyle(Color.appPrimaryText)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .liquidGlass(cornerRadius: 999, interactive: true)
                .contentShape(Capsule())
            }
            .accessibilityLabel("样片对比，上原始下效果")

            Button { closeControlPanel() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.appPrimaryText)
                    .frame(width: ButtonSize.compact, height: ButtonSize.compact)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            .accessibilityLabel("关闭面板")
        }
        .animation(.tapSelect, value: adj.originalMode)
    }

    private var controlPaletteBody: some View {
        VStack(spacing: 12) {
            HStack {
                Button {
                    if let backup = paletteBackup {
                        adj.paletteTone = backup.tone
                        adj.paletteColor = backup.color
                        adj.paletteIntensity = backup.intensity
                    }
                    paletteBackup = nil
                    withAnimation(glassSpring) { controlShowsPalette = false }
                    Haptics.impact(.light)
                } label: {
                    Text("取消").font(.subheadline.bold())
                        .foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, 18).padding(.vertical, 8)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                        .contentShape(Capsule())
                }
                Spacer()
                Text("自定义").font(.headline)
                    .foregroundStyle(Color.appPrimaryText.opacity(0.85))
                Spacer()
                Button {
                    paletteBackup = nil
                    withAnimation(glassSpring) { controlShowsPalette = false }
                    Haptics.impact(.light)
                } label: {
                    Text("完成").font(.subheadline.bold())
                        .foregroundStyle(AppTheme.onAccent)
                        .padding(.horizontal, 18).padding(.vertical, 8)
                        .liquidGlass(cornerRadius: 999, interactive: true,
                                     tint: Color.sunset)
                        .contentShape(Capsule())
                }
            }
            PalettePadView(adj: $adj, compact: true).equatable()
        }
    }

    /// 胶片预览（Fu 2026-12-29 定）：「自定义」移到风格名
    /// 右侧空位（风格名居中、左侧留空对称），原自定义整行
    /// 收缩删除；滤镜下默认显示模拟强度，小/大卡片同布局
    /// 不跳位，展开态强度不再重复一份、质感整体上移
    private var compactFilmBody: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
                StyleThumbnailStrip(
                    stock: $stock, adj: adj, cubeCache: cubeCache,
                    baseImage: drawerSnapshot,
                    refreshToken: drawerSnapshotToken,
                    onCustomize: nil,
                    precache: true).equatable()
                Button {
                    paletteBackup = (adj.paletteTone, adj.paletteColor,
                                     adj.paletteIntensity)
                    withAnimation(glassSpring) {
                        controlExpanded = false
                        controlShowsPalette = true
                    }
                    Haptics.impact(.light)
                } label: {
                    Text("自定义")
                        .font(.subheadline.bold())
                        .foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 8)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                        .contentShape(Capsule())
                }
                .accessibilityLabel("自定义调色板")
            }
            AnyView(strengthRow)
        }
    }

    /// 展开态详细调节（续批七十一合并原二级/三级）：
    /// 强度/质感/画质/画幅/相机介绍/导入 LUT 同页，
    /// 画质与画幅并入此页；「色彩配置」整段删除
    /// （与机型条+风格预览重复选风格、强度重复一份）。
    /// 各区 AnyView 擦除保泛型嵌套封顶（续批六十二）。
    private var controlPanelBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            // 强度已在滤镜下默认显示，展开态只接质感上移
            TextureControlsView(adj: $adj).equatable()
            AnyView(qualitySection)
            AnyView(aspectSection)
            // 相机介绍整块已删（续批七十三，含图标/标签/
            // 文字），导入 LUT 直接接在画幅下方
            AnyView(importedLUTSection)
        }
        .padding(.top, 4)
    }

    /// 导入 LUT：文件选择导入 .cube，列表可选可删
    private var importedLUTSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("导入 LUT").font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                Spacer()
                Button {
                    showLUTImporter = true
                    Haptics.impact(.light)
                } label: {
                    Label("导入 .cube", systemImage: "plus.circle.fill")
                        .font(.caption.bold()).foregroundStyle(Color.sunset)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
            }
            if importedLUTNames.isEmpty {
                Text("还没有导入的 LUT，点右上角从「文件」选 .cube")
                    .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.5))
            } else {
                ForEach(importedLUTNames, id: \.self) { name in
                    HStack(spacing: 10) {
                        Button {
                            withAnimation(.tapSelect) {
                                stock = FilmStock.importedLUT(name: name)
                            }
                            Haptics.impact(.light)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: stock.cubeName == name
                                      && stock.cameraID == "custom"
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(Color.sunset)
                                Text(name).font(.subheadline).foregroundStyle(Color.appPrimaryText)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Button {
                            deleteImportedLUT(name: name)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption).foregroundStyle(Color.appPrimaryText.opacity(0.75))
                                .frame(width: 32, height: 32)
                                .liquidGlass(cornerRadius: 999, interactive: true)
                        }
                        .accessibilityLabel("删除 \(name)")
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .liquidGlass(cornerRadius: GlassRadius.capsule, interactive: true)
                }
            }
        }
    }

    private func handleLUTImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let source = urls.first else {
            if case .failure = result { showToast("导入失败，请重试") }
            return
        }
        let name = source.deletingPathExtension().lastPathComponent
        guard source.pathExtension.lowercased() == "cube" else {
            showToast("只支持 .cube 文件")
            return
        }
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        guard let docs = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first else { return }
        let dir = docs.appendingPathComponent("LUTs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent("\(name).cube")
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: source, to: dest)
        } catch {
            showToast("导入失败：\(error.localizedDescription)")
            return
        }
        guard let lut = CubeLUT.parse(url: dest) else {
            try? FileManager.default.removeItem(at: dest)
            showToast("这个 .cube 解析不了（需 LUT_3D_SIZE）")
            return
        }
        cubeCache[name] = lut
        if !importedLUTNames.contains(name) {
            importedLUTNames.append(name)
            importedLUTNames.sort()
        }
        stock = FilmStock.importedLUT(name: name)
        showToast("已导入并应用 \(name)")
    }

    private func deleteImportedLUT(name: String) {
        if let docs = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(
                at: docs.appendingPathComponent("LUTs/\(name).cube"))
        }
        cubeCache[name] = nil
        importedLUTNames.removeAll { $0 == name }
        if stock.cameraID == "custom" && stock.cubeName == name {
            stock = FilmStock.all[0]
        }
        showToast("已删除 \(name)")
    }

    private var strengthRow: some View {
        HStack(spacing: 12) {
            Text("模拟强度").font(.subheadline).foregroundStyle(Color.appPrimaryText)
                .lineLimit(1)
                .frame(width: 76, alignment: .leading)
            GuardedSlider(value: $adj.strength, range: 0...1, tint: Color.appPrimaryText)
            Text("\(Int((adj.strength * 100).rounded()))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color.appPrimaryText.opacity(0.75))
                .frame(width: 36, alignment: .trailing)
        }
    }

    /// 原生/油润页（最少项）：只留锐化开关（开=原生，关=油润）；
    /// 恢复模拟走上方胶片预设。防抖/HDR/Live/像素/画幅在顶部调整。
    private var originalPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(currentLookName)直拍：胶片与质感不生效，切胶片预设恢复模拟。防抖 / HDR / Live / 像素 / 画幅在主界面顶部调整")
                .font(.caption).foregroundStyle(Color.appPrimaryText.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            // 锐化开关即原生/油润切换：走完整预设（锐化、曝光、
            // 像素与成片记录名一起变），不留半套状态
            SharpeningToggle(isOn: Binding(
                get: { adj.sharpeningEnabled },
                set: { applyPreset($0 ? "原生" : "油润") }))
        }
    }

    // MARK: 展开调节分区（画质/画幅，续批七十一合并）
    // 「色彩配置」已删：选风格走机型条+预览条，强度只留一份。

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("画质").font(.headline).foregroundStyle(Color.appPrimaryText)
            // 清晰与锐化合并：只有一个锐化开关。胶片默认关（切胶片
            // 预设强制回关），这里可手动开，下次切胶片再回默认关
            SharpeningToggle(isOn: $adj.sharpeningEnabled)
        }
        .disabled(adj.originalMode)
        .opacity(adj.originalMode ? 0.4 : 1)
    }

    private var aspectSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("画幅比例").font(.headline).foregroundStyle(Color.appPrimaryText)
            Text(camera.position == .front
                 ? "前置画幅与后置一致，4:3 / 3:2 / 1:1 / 16:9 都可切"
                 : "4:3 / 3:2 / 1:1 / 16:9，前后置都可切")
                .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.5))
            HStack(spacing: 10) {
                ForEach(CaptureAspect.allCases, id: \.label) { option in
                    let selected = aspect == option && !frontLandscapeActive
                    Button {
                        // 选竖构图画幅即退出前置横构图，所选立即生效
                        withAnimation(glassSpring) {
                            aspect = option
                            if camera.frontLandscapeSim {
                                camera.setFrontLandscapeSim(false)
                            }
                        }
                        camera.captureAspect = option.value
                        Haptics.impact(.light)
                    } label: {
                        Text(option.label)
                            .font(.headline)
                            .foregroundStyle(selected ? AppTheme.onAccent : Color.appPrimaryText)
                            .frame(maxWidth: .infinity).frame(height: ButtonSize.regular)
                            // 单层：只留液态玻璃胶囊，去掉半径16
                            // 矩形描边 overlay（与胶囊缘错位成双层遮罩）
                            .liquidGlass(cornerRadius: GlassRadius.capsule, interactive: true, tint: selected ? Color.sunset : nil)
                            .scaleEffect(selected ? 1.03 : 1)
                    }
                    .animation(.tapSelect, value: selected)
                    .accessibilityLabel("画幅 \(option.label)")
                    .accessibilityValue(selected ? "已选" : "")
                }
            }
            // 横屏前置选项只在前置摄像头时出现在画幅处，后置不出现
            if camera.position == .front {
                frontLandscapeToggleRow
            }
        }
    }

    /// 前置横构图（仿 iPhone 17 前置横构图）：竖握前置拍 4:3 横图，
    /// 开启且前置时取景框切横构图布局；后置不出现此选项。
    private var frontLandscapeToggleRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("横屏前置").font(.subheadline).foregroundStyle(Color.appPrimaryText)
                Text("竖握前置拍 4:3 横图，取景框同步变横")
                    .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.5))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { camera.frontLandscapeSim },
                set: { on in
                    withAnimation(glassSpring) { camera.setFrontLandscapeSim(on) }
                    Haptics.impact(.light)
                    showToast(on ? "横屏前置开：4:3 横构图"
                                 : "横屏前置关")
                }))
                .labelsHidden()
                .tint(Color.sunset)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .liquidGlass(cornerRadius: GlassRadius.small, interactive: true)
        .accessibilityLabel("横屏前置")
    }

    /// 相机条排序：含收藏风格的相机排前面，其余保持原顺序。
    /// favorites 是共享状态源，星标一改这里立即重排。
    /// 相机 -> 风格 id 集（静态预计算）：面板开着拖滑杆时 body
    /// 反复重算，旧版每次都 filter 全风格表建新数组
    private static let stockIDsByCamera: [String: Set<String>] = {
        var map: [String: Set<String>] = [:]
        for item in FilmStock.all {
            map[item.cameraID, default: []].insert(item.id)
        }
        return map
    }()

    private var orderedCameras: [FilmStock.CameraSimulation] {
        FilmStock.cameras.filter { cameraHasFavorite($0.id) }
            + FilmStock.cameras.filter { !cameraHasFavorite($0.id) }
    }

    private func cameraHasFavorite(_ cameraID: String) -> Bool {
        guard let ids = Self.stockIDsByCamera[cameraID] else { return false }
        return !ids.isDisjoint(with: favorites.ids)
    }

    /// 模拟相机栏（最上，胶片/质感与原图下方）：横滑选相机，收藏置顶。
    /// 与下方风格条双向滚动同步：点相机 -> stock 变 -> 风格条
    /// onChange 跟随居中；点风格（跨相机）-> stock.cameraID 变 ->
    /// 本条 onChange 跟随居中。scrollTo 不改选中，不成环；
    /// lastScrolledCameraID 去重本条点选与 onChange 的同一次滚动。
    private var cameraStripSection: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(orderedCameras) { cameraItem in
                        let selected = stock.cameraID == cameraItem.id
                        Button {
                            lastScrolledCameraID = cameraItem.id
                            // 点相机优先落到该相机收藏的风格（置顶的意义所在）
                            withAnimation(.tapSelect) {
                                if let first = favorites.ordered(
                                    FilmStock.stocks(forCamera: cameraItem.id)).first {
                                    stock = first
                                }
                            }
                            Haptics.impact(.light)
                            withAnimation(.tapSelect) {
                                proxy.scrollTo(cameraItem.id, anchor: .center)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "camera.fill")
                                    .font(.system(size: 16, weight: .medium))
                                if cameraHasFavorite(cameraItem.id) {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(selected ? AppTheme.onAccent : Color.sunset)
                                }
                                Text(cameraItem.name)
                                    .font(.subheadline.bold())
                                    .lineLimit(1)
                            }
                            .foregroundStyle(selected ? AppTheme.onAccent : Color.appPrimaryText)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            // 长按不出现框中框（续批四十）：
                            // 横滑条不用 interactive 玻璃触摸
                            // 高光、不叠描边框，滑动功能不变
                            .liquidGlass(cornerRadius: 999, interactive: false,
                                        tint: selected ? Color.sunset : nil)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(cameraItem.id)
                        .animation(.tapSelect, value: selected)
                        .disabled(adj.originalMode)
                        .opacity(adj.originalMode ? 0.4 : 1)
                        .accessibilityLabel(cameraItem.name)
                        .accessibilityValue(selected ? "当前" : "")
                    }
                }
                .padding(.vertical, 2)
            }
            .onAppear {
                lastScrolledCameraID = stock.cameraID
                proxy.scrollTo(stock.cameraID, anchor: .center)
            }
            .onChange(of: stock.cameraID) { _, newID in
                guard lastScrolledCameraID != newID else { return }
                lastScrolledCameraID = newID
                withAnimation(.tapSelect) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }

    private func showToast(_ text: String) {
        toastToken += 1
        let token = toastToken
        withAnimation(glassSpring) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if toastToken == token {
                withAnimation(glassSpring) { toast = nil }
            }
        }
    }
}



// MARK: - Metal 实时预览（与成片同一管线）

/// Equatable：父视图因无关 @Published 发布重渲染时，参数未变的
/// 预览整棵跳过（不调 updateUIView）。cubeLUT 只比维度+数据量
/// （比 Data 全量太贵；同名 LUT 内容被替换的极端情况靠 stock
/// 变化或重进页面刷新，见报告风险项）。
/// 视频模式原生预览：AVCaptureVideoPreviewLayer 直连会话，
/// 系统默认管线（Fu 定版），不套滤镜/帧处理，帧率与录制
/// 档位天然一致，HDR 点亮由系统预览层负责。
struct NativeVideoPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass {
            AVCaptureVideoPreviewLayer.self
        }
        var previewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }
    }
    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        Self.applyRotation(view.previewLayer)
        return view
    }
    func updateUIView(_ view: PreviewUIView, context: Context) {
        if view.previewLayer.session !== session {
            view.previewLayer.session = session
        }
        Self.applyRotation(view.previewLayer)
    }
    /// 销毁顺序：切出视频先解绑预览层与会话，再让系统
    /// 回收视图——不留指向重配中会话的残留句柄
    static func dismantleUIView(_ view: PreviewUIView,
                                coordinator: ()) {
        view.previewLayer.session = nil
    }
    /// 预览层方向恒竖屏 90：连接不存在/未启用/不支持
    /// 时跳过不硬设（切视频瞬间会话正在重配，连接可能
    /// 暂缺，updateUIView 会在重配后再次调用补设）
    private static func applyRotation(
        _ layer: AVCaptureVideoPreviewLayer) {
        guard let conn = layer.connection, conn.isEnabled,
              conn.isActive,
              conn.videoRotationAngle != 90,
              conn.isVideoRotationAngleSupported(90) else { return }
        conn.videoRotationAngle = 90
    }
}

struct FilmPreviewView: UIViewRepresentable, Equatable {
    let camera: CameraManager
    let stock: FilmStock
    let adj: FilmAdjustments
    let cubeLUT: CubeLUT?
    var zebra: Bool = false
    /// 视频模式直通原帧：不套胶片滤镜/颗粒（原始相机）
    var rawPreview: Bool = false
    /// 点按对焦点（成片归一化）：预览管线焦点定位
    var focusPoint: CGPoint? = nil
    var hdrPreview: Bool = false
    /// Live 档亮预览（续批六十九）：与视频同亮度口径
    var brightPreview: Bool = false
    /// 省电自适应帧率：常态 60、发热 fair 45、闲置/
    /// serious/低电量 30；只降预览呈现，成片不变
    var previewFPS: Int = 60
    /// 闲置降宽 854->720（面板/发热的 640 档优先）
    var idlePreview: Bool = false
    var reducedPreview: Bool = false
    /// 扩展动态范围预览（续批六十一）：仅视频直通与
    /// 原生/油润（originalMode）走 EDR 提亮贴近视频
    /// 亮度；模拟相机胶片预览按 SDR 受控动态范围看
    /// 准肤色/边缘，不用 gain map 逻辑二次拔高亮度
    /// 误判（成片落盘再走 gain map 守门）
    var extendedPreview: Bool {
        rawPreview || brightPreview || (hdrPreview && adj.originalMode)
    }

    static func == (lhs: FilmPreviewView, rhs: FilmPreviewView) -> Bool {
        lhs.camera === rhs.camera
            && lhs.stock == rhs.stock
            && lhs.adj == rhs.adj
            && lhs.cubeLUT?.id == rhs.cubeLUT?.id
            && lhs.zebra == rhs.zebra
            && lhs.rawPreview == rhs.rawPreview
            && lhs.focusPoint == rhs.focusPoint
            && lhs.hdrPreview == rhs.hdrPreview
            && lhs.brightPreview == rhs.brightPreview
            && lhs.previewFPS == rhs.previewFPS
            && lhs.idlePreview == rhs.idlePreview
            && lhs.reducedPreview == rhs.reducedPreview
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        BootLog.write("FilmPreviewView makeUIView")
        guard let device = FilmProcessor.metalDevice else {
            BootLog.write("Metal device unavailable, fallback view")
            let fallback = UIView()
            fallback.backgroundColor = .black
            return fallback
        }
        let view = MTKView(frame: .zero, device: device)
        view.delegate = context.coordinator
        view.framebufferOnly = false
        // bgra8Unorm（非 _srgb）：CIContext 以显式 sRGB 渲染写入，
        // 数值即 sRGB 编码原样显示；用 _srgb 会二次 gamma 洗淡色彩。
        // rgba16Float + EDR layer：视频 HLG 帧高亮能冲出 SDR 白，
        // 旧 bgra8Unorm 把预览钳在 SDR，屏幕不高亮（录制文件本身
        // 是 Dolby Vision）。拍照/胶片预览仍按 sRGB 渲染不变。
        view.colorPixelFormat = .rgba16Float
        if let metalLayer = view.layer as? CAMetalLayer {
            // EDR 只在扩展预览时开：SDR 胶片预览常开 EDR
            // 让屏幕保持高亮模式白耗电（省电专项）
            metalLayer.wantsExtendedDynamicRangeContent =
                extendedPreview
        }
        view.depthStencilPixelFormat = .invalid
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        // 60 帧跟手（Fu：丝滑不卡顿）；预览已降采样 960 宽，
        // 16 Pro GPU 余量足，拍照/视频统一 60
        view.preferredFramesPerSecond = previewFPS
        context.coordinator.apply(stock: stock, adj: adj, cubeLUT: cubeLUT,
                                  zebra: zebra, rawPreview: rawPreview,
                                  focusPoint: focusPoint,
                                  hdrPreview: hdrPreview,
                                  brightPreview: brightPreview,
                                  previewFPS: previewFPS,
                                  idlePreview: idlePreview,
                                  reducedPreview: reducedPreview)
        // 初始 colorspace 在这里设好：updateUIView 只在直通/HDR
        // 状态变化时重设，若以视频直通状态重建预览也不能漏设。
        // HDR 预览必须走扩展色域 layer：sRGB layer 会把 >1 的
        // 高光钳回 SDR 白，曝光再加也只是洗淡（旧版问题）。
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.colorspace = extendedPreview
                ? Coordinator.extendedP3Space
                : FilmProcessor.sRGBSpace
        }
        camera.onFrame = { [weak coordinator = context.coordinator] image in
            if coordinator?.submitFrame(image) == true {
                BootLog.write("first camera frame")
            }
        }
        BootLog.write("MTKView created")
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        // 只在参数真变时写 coordinator（apply 内部逐项比对），
        // colorspace 只在直通/HDR 状态切换时重设，不逐次重建
        // previewFPS/idlePreview 必须一并传：旧版漏传走
        // 默认值 60/false，每次 update 都把 coordinator
        // 已存的降频档冲回并 bump paramsVersion，同一帧
        // 被迫重跑管线、降频门也失效（流畅专项修复）
        let spaceChanged = context.coordinator.apply(
            stock: stock, adj: adj, cubeLUT: cubeLUT, zebra: zebra,
            rawPreview: rawPreview, focusPoint: focusPoint,
            hdrPreview: hdrPreview, brightPreview: brightPreview,
            previewFPS: previewFPS, idlePreview: idlePreview,
            reducedPreview: reducedPreview)
        if spaceChanged, let metalLayer = view.layer as? CAMetalLayer {
            // 视频直通/HDR 预览走 extended linear P3 显示 EDR 高亮；
            // HDR 关的胶片预览走 sRGB 与成片一致
            metalLayer.colorspace = extendedPreview
                ? Coordinator.extendedP3Space
                : FilmProcessor.sRGBSpace
        }
        if let mtk = view as? MTKView,
           mtk.preferredFramesPerSecond != previewFPS {
            mtk.preferredFramesPerSecond = previewFPS
        }
        if let metalLayer = view.layer as? CAMetalLayer,
           metalLayer.wantsExtendedDynamicRangeContent
               != extendedPreview {
            metalLayer.wantsExtendedDynamicRangeContent =
                extendedPreview
        }
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.clearFrame()   // 释放最后一帧，不占像素缓冲
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        /// 视频直通显示色域（缓存：原先 draw 每帧新建 CGColorSpace）
        static let extendedP3Space = CGColorSpace(
            name: CGColorSpace.extendedLinearDisplayP3)

        private let lock = NSLock()
        private var latestImage: CIImage?
        private var frameCounter = 0
        private var hasReceivedFrame = false
        private var stock: FilmStock = FilmStock.all[0]
        private var adj = FilmAdjustments()
        private var cubeLUT: CubeLUT?
        private var zebra = false
        private var rawPreview = false
        private var focusPoint: CGPoint?
        private var hdrPreview = false
        private var brightPreview = false
        private var previewFPS = 60
        private var idlePreview = false
        private var reducedPreview = false
        /// 参数版本：任一预览参数真变时 +1，draw 据此判断
        /// 「同一帧是否需要重绘」（参数变了哪怕帧没变也要重绘）
        private var paramsVersion = 0
        private var frameSeed: CGFloat = 0
        private var commandQueue: MTLCommandQueue?

        /// 一帧绘制所需的全部输入，一次加锁快照取齐
        /// （原先 draw 里逐属性加锁 7 次/帧）
        struct Snapshot {
            let image: CIImage
            let stock: FilmStock
            let adj: FilmAdjustments
            let cubeLUT: CubeLUT?
            let zebra: Bool
            let rawPreview: Bool
            let focusPoint: CGPoint?
            let hdrPreview: Bool
            let brightPreview: Bool
            let previewFPS: Int
            let idlePreview: Bool
            let reducedPreview: Bool
            let frameCounter: Int
            let paramsVersion: Int
        }

        /// 采集线程回调：存帧 + 计数，返回是否首帧（供日志）。
        /// 只保留最新一帧，旧帧直接丢弃，不排队积压。
        func submitFrame(_ image: CIImage) -> Bool {
            lock.lock()
            latestImage = image
            frameCounter += 1
            let isFirst = !hasReceivedFrame
            hasReceivedFrame = true
            lock.unlock()
            return isFirst
        }

        func clearFrame() {
            lock.lock()
            latestImage = nil
            hasReceivedFrame = false
            lock.unlock()
            hasDrawnFullFrame = false
        }

        /// 主线程写入预览参数：逐项比对，真变才赋值并 bump 版本。
        /// 返回直通/HDR 状态是否变化（调用方据此切 layer colorspace）。
        @discardableResult
        func apply(stock: FilmStock, adj: FilmAdjustments, cubeLUT: CubeLUT?,
                   zebra: Bool, rawPreview: Bool,
                   focusPoint: CGPoint?, hdrPreview: Bool = false,
                   brightPreview: Bool = false,
                   previewFPS: Int = 60,
                   idlePreview: Bool = false,
                   reducedPreview: Bool = false) -> Bool {
            lock.lock()
            var changed = false
            if self.stock != stock { self.stock = stock; changed = true }
            // 原生/胶片切换改扩展预览口径（续批六十一），
            // layer colorspace 须同步切，防上一档残留
            let originalChanged =
                self.adj.originalMode != adj.originalMode
            if self.adj != adj { self.adj = adj; changed = true }
            if self.cubeLUT?.id != cubeLUT?.id {
                self.cubeLUT = cubeLUT; changed = true
            }
            if self.zebra != zebra { self.zebra = zebra; changed = true }
            let rawChanged = self.rawPreview != rawPreview
            if rawChanged { self.rawPreview = rawPreview; changed = true }
            let hdrChanged = self.hdrPreview != hdrPreview
            let brightChanged = self.brightPreview != brightPreview
            if self.focusPoint != focusPoint {
                self.focusPoint = focusPoint; changed = true
            }
            if hdrChanged { self.hdrPreview = hdrPreview; changed = true }
            if brightChanged {
                self.brightPreview = brightPreview; changed = true
            }
            if self.previewFPS != previewFPS {
                self.previewFPS = previewFPS; changed = true
            }
            if self.idlePreview != idlePreview {
                self.idlePreview = idlePreview; changed = true
            }
            if self.reducedPreview != reducedPreview {
                self.reducedPreview = reducedPreview; changed = true
            }
            if changed { paramsVersion += 1 }
            lock.unlock()
            return rawChanged || hdrChanged || brightChanged
                || originalChanged
        }

        func snapshot() -> Snapshot? {
            lock.lock()
            defer { lock.unlock() }
            guard let latestImage else { return nil }
            return Snapshot(image: latestImage, stock: stock, adj: adj,
                            cubeLUT: cubeLUT, zebra: zebra,
                            rawPreview: rawPreview, focusPoint: focusPoint,
                            hdrPreview: hdrPreview,
                            brightPreview: brightPreview,
                            previewFPS: previewFPS,
                            idlePreview: idlePreview,
                            reducedPreview: reducedPreview,
                            frameCounter: frameCounter,
                            paramsVersion: paramsVersion)
        }

        // 上次已呈现的帧/参数/尺寸（只在 draw 的主线程读写）
        private var lastDrawnFrame = -1
        private var lastDrawnParamsVersion = -1
        private var lastDrawnSize = CGSize.zero
        private var lastDrawnAt: TimeInterval = 0
        private var hasDrawnFullFrame = false

        private var drawCount = 0
        private var lastStockID = ""
        /// 四段计时标签缓存（流畅专项）：模式/风格/
        /// 热状态不变不逐帧拼字符串，热状态本身已
        /// 1 秒缓存，标签最多秒级刷新
        private var timingLabel = ""
        private var timingLabelKey = ""
        private var timingLabelAt: TimeInterval = 0
        // 性能专项帧统计：呈现帧的 CPU 编码耗时累计，
        // 每 600 帧汇总一行日志（均值>12ms 才写，
        // 正常流畅时零日志），真机定位卡顿档位不靠猜

        /// 高光掩膜增亮：亮度掩膜（0.55 以下为 0、0.9 以上近 1
        /// 平滑过渡）把曝光增亮只压在高光区，增亮版与原图按
        /// 掩膜混合；overallEV 是全图轻抬（原生贴近视频亮度，
        /// 胶片只给 0.05 防洗色）。预览降采样尺寸下每帧多跑
        /// 4 个小滤镜，GPU 余量内；任一步失败回退原图不崩。
        /// 增亮固定参数复用（流畅专项）：数值与旧版
        /// 逐字一致，只免逐帧新建 CIVector/字典分配
        private static let lumaParams: [String: Any] = [
            "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)]
        private static let maskCurveParams: [String: Any] = [
            "inputPoint0": CIVector(x: 0, y: 0),
            "inputPoint1": CIVector(x: 0.55, y: 0),
            "inputPoint2": CIVector(x: 0.75, y: 0.35),
            "inputPoint3": CIVector(x: 0.9, y: 0.8),
            "inputPoint4": CIVector(x: 1, y: 1)]

        static func hdrHighlightBoost(_ image: CIImage,
                                      overallEV: Double,
                                      highlightEV: Double,
                                      shoulder75: Double = 0.72,
                                      shoulderTop: Double = 0.92) -> CIImage {
            // 提亮前先高光软肩（续批七十四）：0.75 以上慢收口，
            // 强光主体不被 EDR 提亮顶成死白；中间调不动。
            // 原片/油润预览对齐成片档传更缓的肩（见 draw），
            // 旧肩 1.0→0.92 先压暗再小抬，预览恒比带 gain
            // map 的成片暗一截（Fu 2026-12-30）
            let shouldered = image.applyingFilter(
                "CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0),
                    "inputPoint1": CIVector(x: 0.25, y: 0.25),
                    "inputPoint2": CIVector(x: 0.5, y: 0.5),
                    "inputPoint3": CIVector(x: 0.75, y: shoulder75),
                    "inputPoint4": CIVector(x: 1, y: shoulderTop)])
            let base = overallEV == 0 ? shouldered : shouldered.applyingFilter(
                "CIExposureAdjust", parameters: [kCIInputEVKey: overallEV])
            let luminance = base.applyingFilter(
                "CIColorMatrix", parameters: Self.lumaParams)
            let mask = luminance.applyingFilter(
                "CIToneCurve", parameters: Self.maskCurveParams)
            let boosted = base.applyingFilter(
                "CIExposureAdjust", parameters: [kCIInputEVKey: highlightEV])
            return boosted.applyingFilter(
                "CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: base,
                    kCIInputMaskImageKey: mask])
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            lastDrawnSize = .zero   // 尺寸变了强制重绘，不走跳过
            if drawCount == 0 {
                BootLog.write("drawableSizeWillChange \(Int(size.width))x\(Int(size.height))")
            }
        }

        func draw(in view: MTKView) {
          autoreleasepool {
            guard let snap = snapshot(),
                  snap.image.extent.width > 0, snap.image.extent.height > 0,
                  snap.image.extent.width.isFinite, snap.image.extent.height.isFinite,
                  view.drawableSize.width > 0, view.drawableSize.height > 0,
                  view.drawableSize.width <= 4096, view.drawableSize.height <= 4096
            else { return }
            // 同一帧 + 同一参数 + 同一尺寸已呈现过就跳过：MTKView
            // 60fps 轮询而相机帧率可能只有 30fps，原先每轮都把
            // 同一帧完整跑一遍胶片管线（颗粒种子逐轮变，看似
            // 动画实则烧 GPU/发热）。跳过后颗粒仍随新相机帧
            // 更新（30fps），观感不变；参数/尺寸一变立即重绘。
            // 距上次呈现超过 0.5s 不跳过：切后台/暂停回来时
            // drawable 内容可能已失效，强制重绘一帧兜底
            // 省电帧率门：降频档参数没变时按目标帧率呈现，
            // 中间帧不跑胶片管线（MTK 轮询同档，双保险防
            // preferredFramesPerSecond 被系统抬回 ProMotion）
            if hasDrawnFullFrame, snap.previewFPS < 60,
               snap.paramsVersion == lastDrawnParamsVersion,
               Date().timeIntervalSince1970 - lastDrawnAt
                   < 0.9 / Double(max(snap.previewFPS, 1)) {
                return
            }
            if hasDrawnFullFrame,
               snap.frameCounter == lastDrawnFrame,
               snap.paramsVersion == lastDrawnParamsVersion,
               view.drawableSize == lastDrawnSize,
               Date().timeIntervalSince1970 - lastDrawnAt < 0.5 {
                return
            }
            guard let drawable = view.currentDrawable else { return }
            let drawStart = Date().timeIntervalSince1970
            var image = snap.image
            if commandQueue == nil { commandQueue = view.device?.makeCommandQueue() }
            guard let commandBuffer = commandQueue?.makeCommandBuffer() else { return }
            drawCount += 1
            let n = drawCount
            if n <= 3 {
                BootLog.write("draw #\(n) begin img=\(Int(image.extent.width))x\(Int(image.extent.height)) drawable=\(Int(view.drawableSize.width))x\(Int(view.drawableSize.height)) tex=\(drawable.texture.width)x\(drawable.texture.height)")
            }
            // 预览降采样：全分辨率逐帧跑胶片管线会爆内存被系统杀掉，
            // 预览只需约 1280px 宽，成片仍走原图全分辨率
            let maxPreviewWidth: CGFloat = snap.reducedPreview
                ? 640 : (snap.rawPreview || snap.idlePreview)
                    ? 720 : 854
            if image.extent.width > maxPreviewWidth {
                let scale = maxPreviewWidth / image.extent.width
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
            if snap.adj.aperture < 15.9, !snap.rawPreview {
                FilmProcessor.shared.submitPreviewDepthFrame(image)
            }
            frameSeed += 1
            // 胶片切换即时生效并留日志：选了哪款、预览用的就是哪款
            let currentStock = snap.stock
            if currentStock.id != lastStockID {
                lastStockID = currentStock.id
                // 切档无残留（续批六十一）：参数快照原子
                // 替换+paramsVersion 强制重绘本已无 adj/
                // LUT 串帧；再清光圈预览掩膜缓存，上一款
                // 的抠图不带进新风格首帧（不做交叉淡化，
                // 淡化本身即残影）
                FilmProcessor.shared.clearPreviewMask()
                BootLog.write("preview stock -> \(currentStock.id)")
            }
            // 首帧先直通渲染验证 drawable 通路，第二帧起才跑完整胶片管线；
            // 若仍崩，日志能区分是渲染通路还是管线滤镜的问题
            let filterStart = Date().timeIntervalSince1970
            var processed = (n == 1 || snap.rawPreview) ? image : FilmProcessor.shared.process(
                image, stock: currentStock, adj: snap.adj, cubeLUT: snap.cubeLUT,
                seed: frameSeed, zebra: snap.zebra, preview: true,
                focusPoint: snap.focusPoint)
            // 胶片预览不提亮（续批六十一）：模拟相机按
            // SDR 看准色彩，gain map 提亮只留视频直通/
            // 原生油润；成片登记后走 gain map 守门
            if n > 1, snap.adj.originalMode, !snap.brightPreview {
                // 原片/油润预览对齐成片亮度（Fu 2026-12-30）：
                // 成片有 Smart HDR 融合 + gain map EDR，取景帧
                // 没有，旧档全图仅 +0.06EV（油润光圈档 0）还先
                // 被软肩压暗，预览恒暗于成片。只提预览、成片
                // 管线不动：中间调全图抬、0.75 以上软肩慢收口
                // 再掩膜补高光，顶端进 EDR headroom 不冲死白
                // （HDR 开：0.5→0.57、1.0→约1.22 EDR；
                // HDR 关走 SDR：抬量收一档、肩压到 0.88，
                // 顶端约 0.97 不钳白）。原生直通与油润
                // （含光圈档 processOriginal 路径）同档。
                processed = Self.hdrHighlightBoost(
                    processed,
                    overallEV: snap.hdrPreview ? 0.20 : 0.14,
                    highlightEV: snap.hdrPreview ? 0.15 : 0,
                    shoulder75: snap.hdrPreview ? 0.745 : 0.73,
                    shoulderTop: snap.hdrPreview ? 0.96 : 0.88)
            } else if n > 1, snap.brightPreview
                || (snap.hdrPreview && snap.rawPreview) {
                // HDR 预览增亮（Fu：原生预览要像视频一样亮堂，
                // 胶片不能洗色）：旧版只给胶片 +0.28EV 全图曝光
                // 且 layer 是 sRGB，高光钳在 SDR 白、中间调被洗；
                // 原生直通更被 !rawPreview 排除、完全没增亮。
                // 现在：高光掩膜加权增亮——亮部冲进 EDR headroom，
                // 中间调/暗部基本不动，胶片色彩不洗；原生（直通）
                // 整体再 +0.18EV + 更强高光，贴近视频 HLG 亮度。
                processed = Self.hdrHighlightBoost(
                    processed,
                    // 续批七十四降档：旧 0.18/0.85 与 0.05/0.55
                    // 强光预览成片同曝；降至约三分之一，
                    // 亮堂保留、高光不冲白
                    overallEV: snap.rawPreview || snap.brightPreview
                        ? 0.06 : 0.0,
                    highlightEV: snap.rawPreview || snap.brightPreview
                        ? 0.30 : 0.18)
            }
            guard processed.extent.width > 0, processed.extent.height > 0,
                  processed.extent.width.isFinite, processed.extent.height.isFinite
            else { return }
            if n <= 3 { BootLog.write("draw #\(n) processed ok") }
            // aspect-fill 到 drawable
            let target = CGRect(origin: .zero, size: view.drawableSize)
            let scale = max(target.width / processed.extent.width,
                            target.height / processed.extent.height)
            guard scale.isFinite, scale > 0 else { return }
            // 缩放+居中合成单个变换（原先两段 transformed 串联，
            // 每帧多建一层 CIImage 节点）
            let dx = (target.width - processed.extent.width * scale) / 2
                - processed.extent.origin.x * scale
            let dy = (target.height - processed.extent.height * scale) / 2
                - processed.extent.origin.y * scale
            let placed = processed.transformed(by: CGAffineTransform(
                a: scale, b: 0, c: 0, d: scale, tx: dx, ty: dy))
            let compositeStart = Date().timeIntervalSince1970
            FilmProcessor.shared.context.render(
                placed, to: drawable.texture, commandBuffer: commandBuffer,
                bounds: target,
                colorSpace: (snap.rawPreview || snap.brightPreview
                    || (snap.hdrPreview && snap.adj.originalMode))
                    ? (Self.extendedP3Space ?? FilmProcessor.sRGBSpace)
                    : FilmProcessor.sRGBSpace)
            if n <= 3 {
                commandBuffer.addCompletedHandler { buffer in
                    BootLog.write("draw #\(n) GPU completed status=\(buffer.status.rawValue) error=\(String(describing: buffer.error))")
                }
                BootLog.write("draw #\(n) render encoded, presenting")
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
            lastDrawnFrame = snap.frameCounter
            lastDrawnParamsVersion = snap.paramsVersion
            lastDrawnSize = view.drawableSize
            lastDrawnAt = Date().timeIntervalSince1970
            // 首帧直通只是验通路，不算完整帧：下一轮同帧也要
            // 跑完整管线，不能被上面的跳过逻辑吞掉
            if n > 1 || snap.rawPreview { hasDrawnFullFrame = true }
            if n == 3 { BootLog.write("preview stable: 3 frames drawn") }
            // 四段耗时记账（只计完整管线帧）：滤镜=
            // process+增亮，合成=render编码+present，
            // 主线程=draw总耗时减前两段（快照/参数/记账）
            if n > 1 {
                let now = Date().timeIntervalSince1970
                let modeKey = snap.rawPreview ? "video/raw"
                    : snap.adj.aperture < 15.9
                        ? "photo-aperture" : "photo"
                // 标签最多秒级刷新：主线程每帧不再加锁
                // 读热标签+拼 key，模式/风格切换最迟
                // 1 秒进新桶（统计口径不变）
                if now - timingLabelAt >= 1 {
                    timingLabelAt = now
                    let key = modeKey + currentStock.id
                        + FrameTiming.thermalLabel()
                    if key != timingLabelKey {
                        timingLabelKey = key
                        timingLabel = "\(modeKey)/\(FrameTiming.thermalLabel()) stock=\(currentStock.id)"
                    }
                }
                FrameTiming.recordBatch([
                    (.filter, (compositeStart - filterStart) * 1000),
                    (.composite, (now - compositeStart) * 1000),
                    (.main, max(0, (now - drawStart)
                        - (compositeStart - filterStart)
                        - (now - compositeStart)) * 1000)],
                    label: timingLabel)
            }
          }
        }
    }
}

// MARK: - 设置页（参考原生相机设置，液态玻璃列表，全部持久化即时生效）

