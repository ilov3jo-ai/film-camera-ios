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

// 液态玻璃与通用 UI 组件（拆包合并，逻辑不变）


// 液态玻璃与通用 UI 组件（续批三十自 ContentView 纯结构拆分，逻辑不变）

extension Color {
    /// 落日橙黄：与 App 图标落日同色（#FF8C3C），全界面统一选中色。
    /// 只用于选中/主操作/关键强调，不铺满；深色面恒用此亮度。
    static let sunset = Color(red: 255 / 255, green: 140 / 255, blue: 60 / 255)
    /// 浅色面上的落日橙（续批七十五）：同色相压深保对比，
    /// 浅底小字/图标不发飘；深色面仍用 sunset 本色。
    static let sunsetOnLight = Color(red: 190 / 255, green: 74 / 255, blue: 14 / 255) // 对浅背板对比 4.58:1
}


/// 配色设计令牌（续批七十五追加，Fu 要求系统化统一）：
/// 所有弹窗/打开面板/菜单/抽屉/信息面板/气泡衬底/同类按钮
/// 共用同一套背板色、描边、文字与选中色，不再各处硬编码。
/// 深浅两套同色系：浅色暖灰白、深色深灰黑（与图标底色同族），
/// 文字对比：浅底近黑字、深底白字；日落橙深色本色、浅色压深。
/// 浓度分两档同色：panelBacking 强档给弹窗/信息卡（文字密集，
/// 防透底花字）；glassPad 弱档给大抽屉/菜单玻璃下垫（保折射，
/// 续批二十四玻璃下垫不透明底会盖死折射的教训不重犯）。
enum AppTheme {
    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? dark : light
        })
    }
    /// 面板背板基色（不透明，浓度由 panelBackingOpacity 乘）：
    /// 浅色暖灰白 #F7F4EE / 深色深灰黑 #121214
    static var panelBase: Color {
        dynamic(light: UIColor(red: 247/255, green: 244/255, blue: 238/255, alpha: 1),
                dark: UIColor(red: 18/255, green: 18/255, blue: 20/255, alpha: 1))
    }
    /// 弹窗/信息面板背板统一浓度（删除确认/照片信息/减弱透明度
    /// 回退面同值，不再一处 0.72 一处 0.86）
    static let panelBackingOpacity: Double = 0.86
    /// 弹窗/信息面板玻璃背板（同令牌同浓度）
    static var panelBacking: Color { panelBase.opacity(panelBackingOpacity) }
    /// 深色背板基色（恒深色拍摄面弱垫专用，不靠 trait 解析，
    /// 浅色外观下抽屉/菜单垫仍是深色保白字，原黑垫同义）
    static let panelBaseDark = Color(red: 18/255, green: 18/255, blue: 20/255)
    /// 大玻璃面弱垫浓度（抽屉/菜单/编辑面板，保折射）：
    /// 深色面/拍摄恒深色 0.10，浅色面 0（免发灰发脏，原值不变）
    static let glassPadOpacity: Double = 0.10
    /// 玻璃描边（浅色黑雾/深色白雾，同一浓度）
    static var stroke: Color {
        dynamic(light: UIColor(white: 0, alpha: 0.12),
                dark: UIColor(white: 1, alpha: 0.16))
    }
    /// 弱填充（分段未选底/标签底/轨道内衬，alpha 调用方乘）
    static var fill: Color { Color.appFill }
    /// 主文字 / 次文字 / 弱文字（同一主色三档浓度）
    static var textPrimary: Color { Color.appPrimaryText }
    static var textSecondary: Color { Color.appPrimaryText.opacity(0.62) }
    static var textTertiary: Color { Color.appPrimaryText.opacity(0.45) }
    /// 选中色：深色日落橙本色 #FF8C3C，浅色压深版保对比
    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.sunset : Color.sunsetOnLight
    }
    /// 落日橙实底上的文字（选中段/主按钮恒黑字，深浅一致）
    static let onAccent = Color.black
    /// 取景面轨道背板（变焦/模式胶囊，恒深底白字不随外观）：
    /// 黑 0.22 + 白 0.08 描边，原值令牌化
    static let trackBacking = Color.black.opacity(0.22)
    static let trackStroke = Color.white.opacity(0.08)
    static let trackText = Color.white.opacity(0.95)
    /// 气泡上下封边（恒黑封死透字，左右透感不变，原值令牌化）
    static func bubbleSeal(_ opacity: Double) -> Color {
        Color.black.opacity(opacity)
    }
    static let bubbleHighlight = Color.white.opacity(0.14)
    /// 遮罩三档：菜单轻压暗 / 抽屉压暗 / 引导强压暗（原值令牌化）
    static let scrimMenu = Color.black.opacity(0.18)
    static let scrimPanel = Color.black.opacity(0.25)
    static let scrimStrong = Color.black.opacity(0.55)
    /// 玻璃阴影（旧系统降级面统一）
    static let glassShadow = Color.black.opacity(0.22)
}

/// 按钮尺寸令牌（续批七十五界面收口）：同页同类等大等距，
/// 左右对称、中心居中；无按钮处不加框。分级为参考不生硬：
/// 顶栏/相册图标 36 视觉档（热区扩 44）、底栏/编辑 44 档、
/// 主操作胶囊 52 高上限；快门原生大尺寸单独一档不动。
enum ButtonSize {
    static let compact: CGFloat = 36
    static let regular: CGFloat = 44
    static let primary: CGFloat = 52
    /// 图标按钮统一热区（视觉可小于热区，左右必须一致）
    static let hit: CGFloat = 44
    /// 胶囊选择器统一（变焦/模式/编辑导航同类同尺寸）
    static let capsuleTrack: CGFloat = 48
    static let capsuleBubble: CGFloat = 38
    /// 主操作胶囊统一高（保存/取消/导出/删除）
    static let capsuleHeight: CGFloat = 38
    static let capsuleWidth: CGFloat = 68
}

// MARK: - 统一点选过渡动画（选中态/菜单/预设共用一套手感）
//
// 所有点选类状态变化（预设、风格、相机、分段选项、页签、顶栏菜单）
// 统一走 tapSelect 弹簧：选中底色/描边/文字颜色平滑过渡，不再生硬
// 跳变；按下时按钮轻微缩放回弹（TapPressButtonStyle）。只作用点选，
// 不碰滑杆拖动（GuardedSlider 自有液态阻尼）与下滑/横滑手势。
extension Animation {
    /// 点选选中态过渡：短弹簧，落定干脆不拖泥带水
    static var tapSelect: Animation {
        .spring(response: 0.26, dampingFraction: 0.88)
    }
    /// 面板/菜单呼出收起（与玻璃形变同一节奏）：
    /// 响应略快、阻尼略高，大面积 clear 玻璃少过冲
    /// 回摆，落定干脆且少几帧折射合成（弹窗流畅批）
    static var panelSpring: Animation {
        .spring(response: 0.32, dampingFraction: 0.90)
    }
    /// 整页呈现（相册/编辑/设置/样片）：系统呈现动画之上再叠一层
    /// 淡入+轻微上浮落定，页面内容不再硬切出现
    static var pageSpring: Animation {
        .spring(response: 0.38, dampingFraction: 0.9)
    }
}

/// 全 App 统一的出现/消失过渡（面板/菜单/浮层共用，不再各写各的）：
/// 底部面板上浮、顶栏菜单下坠展开、居中浮层淡入缩放。
extension AnyTransition {
    /// 底部面板（胶片抽屉/六点面板/信息卡）：短距上浮
    /// + 淡入。不再 move(edge:.bottom) 整高行程——大
    /// 面板要走几百 pt 才落定，体感拖沓且 clear 玻璃
    /// 全程折射合成；36pt 上浮配合弹簧已有升起感。
    static var panelRise: AnyTransition {
        .asymmetric(
            insertion: .offset(y: 36).combined(with: .opacity),
            removal: .offset(y: 28).combined(with: .opacity))
    }
    /// 面板内内容切换（页签/调色板/展开区）：更短的
    /// 14pt 上浮 + 淡入，不再整高 move 抢面板动画
    static var contentRise: AnyTransition {
        .asymmetric(
            insertion: .offset(y: 14).combined(with: .opacity),
            removal: .offset(y: 10).combined(with: .opacity))
    }
    /// 顶栏二级菜单（续批七十）：自按钮下方区域粘性弹出——
    /// 以卡片顶边为锚弹性展开（像从下方粘出来），与按钮
    /// 留间隙不连体、不从天上掉；收起反向缩回顶边。
    static var menuDrop: AnyTransition {
        .asymmetric(
            // 不带负向偏移（续批七十三）：旧版入场上移 4pt
            // 吃掉与按钮的 10-12pt 空隙，体感黏按钮
            // 缩放幅度收小（0.88->0.94）：clear 玻璃大
            // 缩放时文字重栅格化发糊/掉帧，小缩放更顺
            insertion: .scale(scale: 0.94, anchor: .top).combined(with: .opacity),
            removal: .scale(scale: 0.97, anchor: .top).combined(with: .opacity))
    }
    /// 居中浮层（引导/倒计时）：淡入 + 轻缩放
    static var fadeScale: AnyTransition {
        .scale(scale: 0.97).combined(with: .opacity)
    }
}

/// 整页入场：fullScreenCover/sheet 的系统动画只管容器，内容本身
/// 原先是硬切出现的；这里给内容叠淡入 + 14pt 上浮 + 0.985 缩放
/// 的弹簧落定（落定后为恒等变换，不影响布局/手势/键盘）。
/// 减弱动态效果开启时只做短淡入。重返页面（onAppear 再触发）
/// 不重播：entered 已为 true。
struct PageEntranceModifier: ViewModifier {
    var distance: CGFloat = 16
    @State private var entered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .opacity(entered ? 1 : 0)
            .scaleEffect(entered || reduceMotion ? 1 : 0.985)
            .offset(y: entered || reduceMotion ? 0 : distance)
            .onAppear {
                withAnimation(reduceMotion ? .easeOut(duration: 0.2)
                                           : .pageSpring) {
                    entered = true
                }
            }
    }
}

extension View {
    /// 页面内容入场过渡（相册/编辑/设置/样片/版本说明统一）
    func pageEntrance(distance: CGFloat = 16) -> some View {
        modifier(PageEntranceModifier(distance: distance))
    }
}

/// 全 App 点选按压反馈：按下轻缩 + 微淡，松手弹簧弹回。
/// 挂在根视图 buttonStyle 上统一生效，不改变各按钮自身布局/热区，
/// 也不拦截长按收藏、横滑、下滑等手势（ButtonStyle 只管按压视觉）。
struct TapPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.tapSelect, value: configuration.isPressed)
    }
}

/// 锐化开关（带文字状态，Fu 要求一眼看明白）：
/// 开 = 橙色「锐化开」；关 = 灰色斜杠「无锐化」。
struct SharpeningToggle: View {
    @Binding var isOn: Bool
    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 6) {
                ZStack {
                    Image(systemName: "wand.and.stars")
                        .font(.subheadline)
                    if !isOn {
                        Capsule()
                            .fill(Color.gray)
                            .frame(width: 20, height: 2)
                            .rotationEffect(.degrees(-38))
                    }
                }
                Text(isOn ? "锐化开" : "无锐化")
                    .font(.subheadline.bold())
            }
            .foregroundStyle(isOn ? Color.sunset : Color.gray)
        }
        .tint(Color.sunset)
        .animation(.tapSelect, value: isOn)
        .accessibilityLabel(isOn ? "锐化开，原生" : "无锐化，油润自然")
    }
}

// MARK: - 液态玻璃（全 App 统一：菜单/抽屉/面板/胶囊/弹窗）
//
// iOS 26 走原生 glassEffect(.regular[.tint][.interactive])（大玻璃：
// 面板/菜单/按钮全覆盖，选中落日橙染色；玻璃下绝不垫不透明底色，
// 否则折射被盖住看不见——续批二十四根因。可交互玻璃带
// 触摸形变高光）；呼出用 glassEffectID 做按钮 -> 面板的液态形变
// 动画。续批二十：顶栏/底栏/浮层按钮组用 GlassEffectContainer
// 分组（spacing 小、只包按钮组不包主界面/取景/快门/相册网格，
// 防相邻玻璃大面积融合拉变形）；旧系统降级 ultraThinMaterial
// 磨玻璃 + 高光描边 + 阴影，容器退化为普通分组无视觉差。

/// 圆角两档（续批四十三收敛）：小控件/编辑面板一档，
/// 大浮层/抽屉/菜单卡一档；胶囊按钮仍用 999 全圆。
enum GlassRadius {
    /// 小按钮/菜单项/二级选项
    static let control: CGFloat = 16
    /// 小控件/编辑面板
    static let small: CGFloat = 22
    /// 大浮层/抽屉/菜单卡/信息卡/Sheet
    static let large: CGFloat = 32
    /// 工具条/轨道/Toast 全胶囊
    static let capsule: CGFloat = 999
}

/// 图标令牌（续批四十八）：工具栏图标统一 semibold 光学尺寸，
/// 大号空状态/引导图标统一 medium，不再 bold/light 混排。
enum AppIcon {
    static let toolbar: CGFloat = 17
    static let small: CGFloat = 15
    static let large: CGFloat = 44
}
extension View {
    /// SF Symbol 统一字重：默认工具栏 17 semibold
    func appIcon(size: CGFloat = AppIcon.toolbar) -> some View {
        font(.system(size: size, weight: .semibold))
    }
}

struct LiquidGlassModifier: ViewModifier {
    var cornerRadius: CGFloat = GlassRadius.small
    /// 减弱透明度（续批五十）：系统开启时全 App 玻璃统一
    /// 回退近实色面板+细描边，不再折射透底看不清字；
    /// 各页面不各写一套降级判断，源头一处收口
    @Environment(\.accessibilityReduceTransparency)
    private var reduceTransparency
    /// 可交互玻璃（按钮/胶囊）：触摸时液态形变，iOS 26 原生手感
    var interactive: Bool = false
    /// 染色玻璃（选中/主操作）：落日橙 tint 的真玻璃，
    /// 不再实色填充盖住折射（续批二十四大玻璃）
    var tint: Color? = nil
    /// 透明玻璃：Fu 定所有弹窗/面板统一走 clear，
    /// 与光圈弹窗同透度；普通按钮仍默认 regular，
    /// 只有面板/提示面显式开启，避免控件层级一起变透。
    var clearGlass: Bool = false
    @available(iOS 26.0, *)
    private func makeGlass() -> Glass {
        var glass: Glass = clearGlass ? .clear : .regular
        if let tint { glass = glass.tint(tint.opacity(0.55)) } // 落日橙只轻染玻璃，激活态靠文字/图标本身（续批四十八）
        if interactive { glass = glass.interactive() }
        return glass
    }
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(AppTheme.panelBacking,
                            in: RoundedRectangle(cornerRadius: cornerRadius,
                                                 style: .continuous))
                .background((tint ?? Color.clear)
                                .opacity(tint == nil ? 0 : 0.22),
                            in: RoundedRectangle(cornerRadius: cornerRadius,
                                                 style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius,
                                     style: .continuous)
                        .strokeBorder(AppTheme.stroke,
                                      lineWidth: 1))
        } else if #available(iOS 26.0, *) {
            // regular 大玻璃：面板/菜单/按钮统一；tint 只染
            // 玻璃本体，interactive 触摸形变高光
            content.glassEffect(makeGlass(),
                                in: RoundedRectangle(cornerRadius: cornerRadius,
                                                     style: .continuous))
        } else {
            content
                .background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: cornerRadius,
                                                 style: .continuous))
                .background((tint ?? Color.clear).opacity(tint == nil ? 0 : 0.14),
                            in: RoundedRectangle(cornerRadius: cornerRadius,
                                                 style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(colors: [AppTheme.stroke, AppTheme.stroke.opacity(0.35),
                                                    AppTheme.stroke.opacity(0.7)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 1))
                .shadow(color: AppTheme.glassShadow, radius: 10, y: 4)
        }
    }
}

/// 液态玻璃按钮组容器：iOS 26 GlassEffectContainer 让组内
/// 玻璃共享采样/形变过渡；用于变焦/模式胶囊+拖动气泡
/// 同作用域融合（续批四十六）及按钮组。spacing 小控融合，
/// 不包主界面、取景、快门（原生环不变形）与相册网格
/// 角标（每格套玻璃性能红线）。旧系统原样透传。
struct LiquidGlassContainer<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content
    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

extension View {
    /// 把已排好的按钮组收进液态玻璃容器（见上）。
    func liquidGlassContainer(spacing: CGFloat = 8) -> some View {
        LiquidGlassContainer(spacing: spacing) { self }
    }
}

/// 官方式拖动气泡（续批六十三）：模式/变焦胶囊专用。
/// clear interactive 液态玻璃盖在文字上方，靠原生折射放大
/// 气泡下文字（不复制一层放大字，防重影）；无实色填充、
/// 无描边、无阴影，轨道改半透明实色不套玻璃，防双高光。
/// 拖动时横向椭圆拉伸、纵向微胀，尺寸由调用方按轨道
/// 内边距封顶，拉伸后仍不越轨道上下/左右缘。减弱透明度
/// 时退半透明白填充（文字在气泡下仍可见，不被实色盖住）；
/// 旧系统退 ultraThinMaterial 磨玻璃胶囊。
struct LiquidDragBubble: View {
    var width: CGFloat
    var height: CGFloat
    var dragging: Bool
    /// 横向拉伸倍率（模式档宽、拉伸小；变焦档窄、拉伸大）
    var stretchX: CGFloat = 1.12
    @Environment(\.accessibilityReduceTransparency)
    private var reduceTransparency
    /// 内部拉伸态（续批六十五）：由 onChange 独立弹簧驱动，
    /// 不被手势跟手的 disablesAnimations 事务打断——旧版
    /// scaleEffect 直接绑 dragging，每帧禁动画事务把拉伸
    /// 动画掐掉，真机拖动看不到动效
    @State private var stretched = false
    var body: some View {
        ZStack {
            Group {
            if reduceTransparency {
                Capsule().fill(Color.white.opacity(0.16))
                    .overlay(Capsule().strokeBorder(
                        Color.white.opacity(0.35), lineWidth: 1))
            } else if #available(iOS 26.0, *) {
                // 隔离折射采样源：气泡自带独立
                // GlassEffectContainer，与整屏容器
                // (CameraView 根 liquidGlassContainer)
                // 分组，玻璃只采气泡下纯背景，不再把
                // 同组文字层卷进边缘折射(上下透字根源)
                GlassEffectContainer(spacing: 0) {
                    Color.clear
                        .glassEffect(.clear.interactive(),
                                     in: Capsule())
                }
            } else {
                Capsule().fill(Color.white.opacity(0.10))
                    .overlay(Capsule().strokeBorder(
                        Color.white.opacity(0.35), lineWidth: 1))
            }
            }
        }
        .frame(width: width, height: height)
        .scaleEffect(x: stretched ? stretchX : 1,
                     y: stretched ? 1.12 : 1)
        .onChange(of: dragging) { _, now in
            // 拖动左右折射：横向拉伸加宽左右折射带，
            // 弹簧略增过冲，边缘玻璃感更明显；隔离容器
            // 官方透镜：文字在气泡下被折射放大变形
            withAnimation(.spring(response: 0.26,
                                  dampingFraction: 0.50)) {
                stretched = now
            }
        }
        .allowsHitTesting(false)
    }
}

/// 导航透镜文字（防上下透字）：玻璃气泡在文字下层只折射
/// 背景，永不采样字形；透镜放大靠文字副本实现——原文字层
/// 在气泡处挖洞（destinationOut），放大副本以气泡中心为
/// 锚缩放并严格裁进气泡内缩 3pt 的胶囊。字形碎片被裁剪
/// 边界物理截断，上下/左右边缘不可能透出残字；拖动时
/// 气泡在两档之间，洞与副本同步跟手，呈官方透镜观感。
/// 静止放大 1.10、拖动 1.18，弹簧与气泡拉伸同参。
struct LiquidLensText<Content: View>: View {
    var width: CGFloat
    var height: CGFloat
    var bubbleWidth: CGFloat
    var bubbleHeight: CGFloat
    var centerX: CGFloat
    var dragging: Bool
    var stretchX: CGFloat = 1.24
    @ViewBuilder var content: Content
    private var lensW: CGFloat { bubbleWidth * (dragging ? stretchX : 1) }
    private var lensH: CGFloat { bubbleHeight * (dragging ? 1.12 : 1) }
    var body: some View {
        ZStack(alignment: .leading) {
            LiquidDragBubble(width: bubbleWidth, height: bubbleHeight,
                             dragging: dragging, stretchX: stretchX)
                .offset(x: centerX - bubbleWidth / 2)
            content
                .mask {
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.white)
                        Capsule()
                            .frame(width: max(lensW - 2, 0),
                                   height: max(lensH - 2, 0))
                            .offset(x: centerX - (lensW - 2) / 2,
                                    y: (height - (lensH - 2)) / 2)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                    .frame(width: width, height: height,
                           alignment: .leading)
                }
            content
                .scaleEffect(dragging ? 1.18 : 1.10,
                             anchor: UnitPoint(
                                x: width > 0 ? centerX / width : 0.5,
                                y: 0.5))
                .mask {
                    ZStack(alignment: .leading) {
                        Color.clear
                        Capsule()
                            .frame(width: max(lensW - 6, 0),
                                   height: max(lensH - 6, 0))
                            .offset(x: centerX - (lensW - 6) / 2,
                                    y: (height - (lensH - 6)) / 2)
                    }
                    .frame(width: width, height: height,
                           alignment: .leading)
                }
                .accessibilityHidden(true)
        }
        .frame(width: width, height: height, alignment: .leading)
        .animation(.spring(response: 0.26, dampingFraction: 0.50),
                   value: dragging)
        .allowsHitTesting(false)
    }
}

/// 大液态玻璃面：顶/底 Dock、抽屉、菜单卡、编辑面板等
/// 大面积表面统一走这里。Fu 定所有面板与光圈弹窗同透度，
/// 默认 clear 透明玻璃且不垫暗层；拍摄面仍恒深色 scheme
/// 保白字，编辑面板跟随外观。
struct LiquidGlassSurface<Content: View>: View {
    var cornerRadius: CGFloat = GlassRadius.large
    var tint: Color? = nil
    var interactive: Bool = false
    /// 拍摄面恒深色（取景上白字）；编辑面板在浅色页上
    /// 必须跟随外观（续批四十：恒深色把文字逼成白色，
    /// 玻璃面本身随系统变浅，白字压浅底看不清）
    var forceDark: Bool = true
    /// 面板默认透明玻璃；保留开关仅供特殊表面回退 regular。
    var clearGlass: Bool = true
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var colorScheme
    /// clear 面板不垫暗层，否则会把透明度吃掉；
    /// 仅回退 regular 时保留原弱垫。
    private var padOpacity: Double {
        if clearGlass { return 0 }
        return (forceDark || colorScheme == .dark)
            ? AppTheme.glassPadOpacity : 0
    }
    var body: some View {
        content
            .environment(\.colorScheme,
                         forceDark ? .dark : colorScheme)
            .background(AppTheme.panelBaseDark.opacity(padOpacity),
                        in: RoundedRectangle(cornerRadius: cornerRadius,
                                             style: .continuous))
            .liquidGlass(cornerRadius: cornerRadius,
                         interactive: interactive, tint: tint,
                         clearGlass: clearGlass)
    }
}

extension View {
    /// 大玻璃面修饰版（Dock/抽屉/面板/菜单卡）
    func liquidGlassSurface(cornerRadius: CGFloat = GlassRadius.large,
                            tint: Color? = nil,
                            interactive: Bool = false,
                            forceDark: Bool = true,
                            clearGlass: Bool = true) -> some View {
        LiquidGlassSurface(cornerRadius: cornerRadius, tint: tint,
                           interactive: interactive,
                           forceDark: forceDark,
                           clearGlass: clearGlass) { self }
    }
}

/// 玻璃形变标识：同一 id 的按钮与面板之间呼出/收起时液态形变过渡。
/// id 为 nil 时不参与形变（避免按钮与面板同屏时 id 重复）。
struct GlassMorphModifier: ViewModifier {
    var id: String?
    var namespace: Namespace.ID
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), let id {
            content.glassEffectID(id, in: namespace)
        } else {
            content
        }
    }
}

extension View {
    func liquidGlass(cornerRadius: CGFloat = GlassRadius.small, interactive: Bool = false,
                     tint: Color? = nil, clearGlass: Bool = false) -> some View {
        modifier(LiquidGlassModifier(cornerRadius: cornerRadius,
                                     interactive: interactive, tint: tint,
                                     clearGlass: clearGlass))
    }
    func glassMorphID(_ id: String?, in namespace: Namespace.ID) -> some View {
        modifier(GlassMorphModifier(id: id, namespace: namespace))
    }
}

// MARK: - 自 ContentView 迁入的通用 UI 组件（拆包，逻辑不变）

// MARK: - 水印 / 时间戳（样式/位置/自定义文字，拍摄与编辑共用）

extension MarkStyle {
    var uiLabel: String {
        switch self {
        case .off: return "关"
        case .watermark: return "水印"
        case .date: return "日期"
        case .both: return "两者"
        }
    }
    var uiShowsWatermark: Bool { self == .watermark || self == .both }
    var uiShowsDate: Bool { self == .date || self == .both }
}

extension MarkPosition {
    var uiLabel: String {
        switch self {
        case .bottomRight: return "右下"
        case .bottomLeft: return "左下"
        case .topRight: return "右上"
        case .topLeft: return "左上"
        }
    }
    var uiAlignment: Alignment {
        switch self {
        case .bottomRight: return .bottomTrailing
        case .bottomLeft: return .bottomLeading
        case .topRight: return .topTrailing
        case .topLeft: return .topLeading
        }
    }
    var uiIsLeft: Bool { self == .bottomLeft || self == .topLeft }
}

/// 时间戳默认文字（用户未自定义时）：'26 12 27 橙色日期戳式。
/// 取景叠层每次 body 重渲染都会调它：按本地日期缓存一天，
/// 不再逐帧新建 DateFormatter（其创建是毫秒级开销）。
private let dateStampCacheLock = NSLock()
private var cachedDateStamp: (day: String, text: String)?
func defaultDateStampText() -> String {
    let now = Date()
    let parts = Calendar.current.dateComponents([.year, .month, .day], from: now)
    let day = "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    dateStampCacheLock.lock()
    if let cached = cachedDateStamp, cached.day == day {
        dateStampCacheLock.unlock()
        return cached.text
    }
    dateStampCacheLock.unlock()
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.dateFormat = "'\u{2019}'yy MM dd"
    let text = formatter.string(from: now)
    dateStampCacheLock.lock()
    cachedDateStamp = (day, text)
    dateStampCacheLock.unlock()
    return text
}

/// 水印/日期样式 + 位置 + 时间戳文字编辑。改动即写 adj，
/// 取景/编辑预览叠层与导出绘制都读同一 adj，所见即所得。
struct MarkControlsView: View, Equatable {
    /// 只比水印相关字段：设置页其它开关/adj 其它字段变化时整棵跳过
    static func == (lhs: MarkControlsView, rhs: MarkControlsView) -> Bool {
        lhs.adj.markStyle == rhs.adj.markStyle
            && lhs.adj.markPosition == rhs.adj.markPosition
            && lhs.adj.customDateText == rhs.adj.customDateText
    }

    @Binding var adj: FilmAdjustments
    @Environment(\.colorScheme) private var colorScheme
    /// 设置页浅色模式下文字转深色（深色模式保持原白字）
    private var primaryText: Color { colorScheme == .dark ? .white : .black }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("水印 / 日期").font(.subheadline.bold()).foregroundStyle(primaryText)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    ForEach([MarkStyle.off, .watermark, .date, .both], id: \.uiLabel) { style in
                        markSegment(style.uiLabel, selected: adj.markStyle == style) {
                            adj.markStyle = style
                        }
                    }
                }
            }
            if adj.markStyle != .off {
                HStack(spacing: 8) {
                    Text("位置").font(.footnote).foregroundStyle(primaryText.opacity(0.75))
                        .frame(width: 36, alignment: .leading)
                    HStack(spacing: 6) {
                        ForEach([MarkPosition.bottomRight, .bottomLeft,
                                 .topRight, .topLeft], id: \.uiLabel) { position in
                            markSegment(position.uiLabel,
                                        selected: adj.markPosition == position) {
                                adj.markPosition = position
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .transition(.opacity)
            }
            if adj.markStyle.uiShowsDate {
                HStack(spacing: 8) {
                    Text("文字").font(.footnote).foregroundStyle(primaryText.opacity(0.75))
                        .frame(width: 36, alignment: .leading)
                    TextField(defaultDateStampText(), text: $adj.customDateText)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(primaryText)
                        .tint(Color.sunset)
                        .submitLabel(.done)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                    if !adj.customDateText.isEmpty {
                        Button {
                            adj.customDateText = ""
                            Haptics.impact(.light)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.bold())
                                .foregroundStyle(primaryText.opacity(0.75))
                                .frame(width: 28, height: 28)
                                .liquidGlass(cornerRadius: 999, interactive: true)
                        }
                        .accessibilityLabel("恢复默认日期")
                    }
                }
                Text("留空用当天日期；预览与成片同位置同文字")
                    .font(.caption2).foregroundStyle(primaryText.opacity(0.45))
            }
        }
        .animation(.tapSelect, value: adj.markStyle)
        .animation(.tapSelect, value: adj.markPosition)
    }

    private func markSegment(_ title: String, selected: Bool,
                             action: @escaping () -> Void) -> some View {
        Button {
            Haptics.impact(.light)
            withAnimation(.tapSelect) { action() }
        } label: {
            Text(title)
                .font(.footnote.bold())
                .foregroundStyle(selected ? AppTheme.onAccent : primaryText.opacity(0.85))
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .liquidGlass(cornerRadius: 999, interactive: true, tint: selected ? Color.sunset : nil)
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .animation(.tapSelect, value: selected)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "已选" : "")
    }
}

/// 预览叠层：与导出绘制同一位置/文字/配色，实时可见。
/// 调用方把本视图 frame 到实际画面矩形上。
struct MarkPreviewOverlay: View, Equatable {
    var adj: FilmAdjustments

    /// 只比叠层真正用到的字段：曝光/强度等滑杆拖动时 adj 全量
    /// 变化不再让水印叠层跟着重算（合成 Equatable 会比全字段）
    static func == (lhs: MarkPreviewOverlay, rhs: MarkPreviewOverlay) -> Bool {
        lhs.adj.originalMode == rhs.adj.originalMode
            && lhs.adj.markStyle == rhs.adj.markStyle
            && lhs.adj.markPosition == rhs.adj.markPosition
            && lhs.adj.customDateText == rhs.adj.customDateText
    }

    var body: some View {
        if !adj.originalMode && adj.markStyle != .off {
            ZStack(alignment: adj.markPosition.uiAlignment) {
                Color.clear
                VStack(alignment: adj.markPosition.uiIsLeft ? .leading : .trailing,
                       spacing: 2) {
                    if adj.markStyle.uiShowsWatermark {
                        Text("Lueur")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.appPrimaryText.opacity(0.88))
                            .shadow(color: .black.opacity(0.45), radius: 3)
                    }
                    if adj.markStyle.uiShowsDate {
                        Text(adj.customDateText.isEmpty
                             ? defaultDateStampText() : adj.customDateText)
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(red: 1.0, green: 0.55, blue: 0.1))
                            .shadow(color: Color(red: 1, green: 0.3, blue: 0).opacity(0.8),
                                    radius: 4)
                    }
                }
                .lineLimit(1)
                .padding(14)
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - 导出 JPEG（像素尺寸严格 = 原图，修 439MP）

/// 按下/抬起上报的 ButtonStyle：touch down 即回调，
/// 不依赖 DragGesture 与 Button 的手势竞争结果
/// （Live 长按震动一直没感觉：simultaneousGesture
/// 的 onChanged 在真机被 Button 吞掉不触发）。
struct PressReportingButtonStyle: ButtonStyle {
    var onPressChange: (Bool) -> Void
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in
                onPressChange(pressed)
            }
    }
}

/// 液态阻尼滑杆（Fu 要求）：拖动时滑块拉长形变、轨道变粗，
/// 数值带阻尼跟随手指（不瞬间跳），松手弹簧落定；
/// 防误触：只有从滑块附近起手才生效，碰旁边不跳值。
struct GuardedSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var tint: Color = Color.sunset
    /// 拖动开始/结束回调（编辑页松手立即冲刷最后一帧渲染，
    /// 不等防抖窗口）；nil 时行为与旧版完全一致
    var onEditingChanged: ((Bool) -> Void)? = nil
    // 原生 Slider：UIKit 手势方向判定，竖滑让给 ScrollView、
    // 横滑调值。旧自绘 DragGesture(minimumDistance:2) 把竖滑
    // 全吃掉，编辑参数页右侧（滑杆区）上下滑不动、误触多。
    var body: some View {
        Slider(value: $value, in: range,
               onEditingChanged: { editing in onEditingChanged?(editing) })
            .tint(tint)
            .frame(height: 32)
    }
}

// MARK: - 水平仪（取景水平线，CoreMotion 重力方向）

/// 水平仪观察隔离层：只有本视图订阅 LevelMonitor 发布，
/// ContentView 持引用不订阅，倾角更新不再重算整个拍摄页
struct LevelOverlayHost: View {
    @ObservedObject var monitor: LevelMonitor
    var body: some View {
        LevelOverlayView(rollDegrees: monitor.rollDegrees).equatable()
    }
}

/// 录制计时观察隔离层：只有本视图订阅每秒发布，
/// ContentView 持 CameraManager 引用不因计时重算整页
struct RecordingClockHost: View {
    @ObservedObject var clock: RecordingClock
    var body: some View {
        Text(String(format: "%d:%02d",
                    clock.seconds / 60, clock.seconds % 60))
            .font(.subheadline.bold().monospacedDigit())
            .foregroundStyle(Color.appPrimaryText)
    }
}

struct HistogramOverlayHost: View {
    @ObservedObject var store: HistogramStore
    var body: some View {
        // 不要液态框：只显示 RGB 柱体本身，不加玻璃底、描边或内边距。
        // 尺寸沿用原小窗总占位，去框后不引发布局跳动。
        HistogramBarsView(data: store.data).equatable()
            .frame(width: 134, height: 60)
    }
}

/// RGB 直方图柱（只依赖三通道数据，Equatable 跳过无关重渲染）。
/// 三通道半透明叠加，重叠处自然混色；不绘制任何容器框。
struct HistogramBarsView: View, Equatable {
    var data: HistogramData
    var body: some View {
        Canvas { context, size in
            guard !data.isEmpty else { return }
            let channels: [([Double], Color)] = [
                (data.blue, .blue),
                (data.green, .green),
                (data.red, .red),
            ]
            for (bins, color) in channels {
                let barWidth = size.width / CGFloat(bins.count)
                for (i, value) in bins.enumerated() {
                    let height = max(1, CGFloat(value) * size.height)
                    let rect = CGRect(x: CGFloat(i) * barWidth,
                                      y: size.height - height,
                                      width: max(1, barWidth - 1),
                                      height: height)
                    context.fill(Path(rect),
                                 with: .color(color.opacity(0.58)))
                }
            }
        }
    }
}

/// 通用刻度行（静态/量化输入，Equatable 后滑杆拖动不重建 21 根刻度）
struct TickRowView: View, Equatable {
    /// 已点亮刻度数（0...21）；静态刻度传 -1（全灰两档）
    var litCount: Int = -1
    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<21, id: \.self) { i in
                Capsule()
                    .fill(litCount >= 0
                          ? (i < litCount ? Color.sunset
                             : Color.appFill.opacity(0.3))
                          : Color.appFill.opacity(i % 5 == 0 ? 0.55 : 0.28))
                    .frame(width: litCount >= 0 ? 2.5 : 1.5,
                           height: litCount >= 0
                               ? (i % 5 == 0 ? 14 : 9)
                               : (i % 5 == 0 ? 9 : 5))
                if i < 20 { Spacer() }
            }
        }
    }
}

/// 九宫格线（静态内容）：Equatable 后父视图重渲染时整棵跳过 diff，
/// 不随相机状态发布反复重建 Path。
struct GridOverlayView: View, Equatable {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                for i in 1...2 {
                    let x = geo.size.width * CGFloat(i) / 3
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: geo.size.height))
                    let y = geo.size.height * CGFloat(i) / 3
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: geo.size.width, y: y))
                }
            }
            .stroke(Color.appPrimaryText.opacity(0.35), lineWidth: 0.7)
        }
    }
}

/// 水平仪线：只依赖量化后的倾角，Equatable 跳过无关重渲染；
/// 中央长线 + 两侧短线，水平时变黄（原生式）。
struct LevelOverlayView: View, Equatable {
    var rollDegrees: Double
    var body: some View {
        let isLevel = abs(rollDegrees) < 1
        return HStack(spacing: 10) {
            Capsule().frame(width: 18, height: 1)
            Capsule().frame(width: 72, height: 1)
            Capsule().frame(width: 18, height: 1)
        }
        .foregroundStyle(isLevel ? Color.sunset.opacity(0.85) : .white.opacity(0.4))
        .rotationEffect(.degrees(-rollDegrees))
        .animation(.easeOut(duration: 0.12), value: rollDegrees)
    }
}


// MARK: - 质感+颗粒（原生摄影风格，拍摄页与编辑页共用）

/// 原生形式：四档横排选项 + 刻度强度滑杆 + 分隔线右侧颗粒圆形开关。
struct TextureControlsView: View, Equatable {
    @Binding var adj: FilmAdjustments
    /// 滑杆拖动开始/结束（编辑页据此切小图实时渲染/
    /// 松手补清晰帧，续批七十二）；拍摄页不传、行为不变。
    /// Equatable 只比 adj 字段，回调不参与比较
    var onEditingChanged: ((Bool) -> Void)? = nil

    static func == (lhs: TextureControlsView, rhs: TextureControlsView) -> Bool {
        lhs.adj.texture == rhs.adj.texture
            && lhs.adj.grain == rhs.adj.grain
            && lhs.adj.grainEnabled == rhs.adj.grainEnabled
            && lhs.adj.textureIntensity == rhs.adj.textureIntensity
            && lhs.adj.softSkinIntensity == rhs.adj.softSkinIntensity
            && lhs.adj.glowIntensity == rhs.adj.glowIntensity
    }

    var body: some View {
        VStack(spacing: 16) {
            textureStyleRow
            textureIntensityRow
        }
    }

    /// 某档是否正在生效（续批七十三）：标准=三项全零；
    /// 柔肤/光晕/颗粒各看独立强度，可同时亮起表示叠加。
    private func isActive(_ style: TextureStyle) -> Bool {
        switch style {
        case .standard: return !adj.hasTextureEffect
        case .softSkin:
            return adj.softSkinIntensity > 0.01
                || (adj.texture == .softSkin && adj.textureIntensity > 0.01)
        case .glow:
            return adj.glowIntensity > 0.01
                || (adj.texture == .glow && adj.textureIntensity > 0.01)
        case .grain: return adj.grainEnabled && adj.grain > 0.01
        }
    }

    private func select(_ style: TextureStyle) {
        // 先把当前柔肤/光晕镜像存回独立字段，切档不丢值
        if adj.texture == .softSkin {
            adj.softSkinIntensity = adj.textureIntensity
        } else if adj.texture == .glow {
            adj.glowIntensity = adj.textureIntensity
        }
        switch style {
        case .standard:
            // 标准=刚拍的原图：其余三项效果与数值全部重置
            adj.softSkinIntensity = 0
            adj.glowIntensity = 0
            adj.textureIntensity = 0.35
            adj.grain = 0
            adj.grainEnabled = false
        case .softSkin:
            // 点击只切换查看，不自动设强度（续批七十四）：
            // 调整过才亮橙，没调不亮
            adj.textureIntensity = adj.softSkinIntensity
        case .glow:
            adj.textureIntensity = adj.glowIntensity
        case .grain:
            adj.grainEnabled = adj.grain > 0.01
            adj.grainSize = 0.3 + 0.5 * adj.grain
        }
        adj.texture = style
    }

    private var textureStyleRow: some View {
        HStack(spacing: 8) {
            ForEach(TextureStyle.allCases) { style in
                Button {
                    withAnimation(.tapSelect) { select(style) }
                    Haptics.impact(.light)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: style.icon)
                            .font(.system(size: 16, weight: .medium))
                        Text(style.label)
                            .font(.caption.bold())
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .foregroundStyle(isActive(style) ? .black : Color.appPrimaryText)
                    .frame(maxWidth: .infinity)
                    .frame(height: ButtonSize.regular)
                    .background(adj.texture == style && !isActive(style)
                                ? Color.appFill.opacity(0.18) : Color.clear,
                                in: Capsule())
                    .liquidGlass(cornerRadius: 999, interactive: true,
                                    tint: isActive(style) ? Color.sunset : nil)
                    .contentShape(Capsule())
                }
                .animation(.tapSelect, value: isActive(style))
                .accessibilityLabel(style.label)
                .accessibilityValue(isActive(style) ? "已生效" : "")
            }
        }
        .animation(.tapSelect, value: adj.texture)
    }

    /// 强度滑杆：柔肤/光晕 0...65% 封顶（UI 显示 0...100），
    /// 颗粒档滑杆直接调颗粒强度 0...100。数值旁小恢复图标
    /// （续批七十三）：点一下回该档默认值，不突兀。
    private var textureIntensityRow: some View {
        let isGrain = adj.texture == .grain
        let currentValue = isGrain ? adj.grain : adj.textureIntensity
        let defaultValue = isGrain ? 0.5 : 0.35
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text(adj.texture.intensityTitle)
                    .font(.caption).foregroundStyle(Color.appPrimaryText.opacity(0.75))
                Spacer()
                if adj.texture != .standard {
                    Text("\(Int(((isGrain ? adj.grain : adj.textureIntensity / 0.65) * 100).rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.appPrimaryText.opacity(0.75))
                    Button {
                        if isGrain {
                            adj.grain = defaultValue
                            adj.grainEnabled = true
                            adj.grainSize = 0.3 + 0.5 * defaultValue
                        } else {
                            adj.textureIntensity = defaultValue
                            if adj.texture == .softSkin {
                                adj.softSkinIntensity = defaultValue
                            } else if adj.texture == .glow {
                                adj.glowIntensity = defaultValue
                            }
                        }
                        Haptics.impact(.light)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(abs(currentValue - defaultValue) < 0.01
                                             ? Color.appPrimaryText.opacity(0.3)
                                             : Color.appPrimaryText.opacity(0.75))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .disabled(abs(currentValue - defaultValue) < 0.01)
                    .accessibilityLabel("\(adj.texture.intensityTitle)恢复默认")
                }
            }
            VStack(spacing: 2) {
                if isGrain {
                    GuardedSlider(value: Binding(
                        get: { adj.grain },
                        set: { adj.grain = $0; adj.grainEnabled = $0 > 0.001; adj.grainSize = 0.3 + 0.5 * $0 }),
                                  range: 0...1, tint: Color.appPrimaryText,
                                  onEditingChanged: onEditingChanged)
                } else {
                    GuardedSlider(value: Binding(
                        get: { adj.textureIntensity },
                        set: { value in
                            adj.textureIntensity = value
                            if adj.texture == .softSkin {
                                adj.softSkinIntensity = value
                            } else if adj.texture == .glow {
                                adj.glowIntensity = value
                            }
                        }), range: 0...0.65,
                                  tint: Color.appPrimaryText,
                                  onEditingChanged: onEditingChanged)
                }
                TickRowView().equatable()
                    .padding(.horizontal, 2)
            }
            .opacity(adj.texture == .standard ? 0.3 : 1)
            .disabled(adj.texture == .standard)
        }
    }
}

// MARK: - 风格缩略图预缓存（拍摄页：启动/首次打开后台预生成，打开菜单直接取）

/// 旋转取景框图标（照原相机图手绘）：圆角人像框 + 人头肩剪影 +
/// 右上/左下双弯箭头，表示旋转构图方向。
struct RotateFrameIcon: View {
    var active: Bool = false
    var body: some View {
        let color = active ? Color.sunset : Color.white
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(color, lineWidth: 1.6)
                .frame(width: 17, height: 13)
            VStack(spacing: 1) {
                Circle().fill(color).frame(width: 4, height: 4)
                Capsule().fill(color).frame(width: 8, height: 3)
            }
            Image(systemName: "arrow.turn.up.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(color)
                .offset(x: 10, y: -8)
            Image(systemName: "arrow.turn.down.left")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(color)
                .offset(x: -10, y: 8)
        }
        .frame(width: 28, height: 28)
    }
}

extension FilmStock {
    /// 说明文字去掉相机名前缀：大标题（相机条/三级介绍标题）已写相机名，
    /// 下方风格条/色彩配置只留风格说明，不再重复「诺基亚 808 · …」。
    /// note 形如「诺基亚 808 · 墨绿深蔚 · 浓郁」->「墨绿深蔚 · 浓郁」；
    /// 去前缀后与风格名相同（导入 LUT）时返回空串，避免与标题重字。
    var noteWithoutCameraPrefix: String {
        let stripped = strippingCameraPrefix(from: note)
        return stripped == name ? "" : stripped
    }

    /// 通用去前缀：文字以相机名开头时去掉相机名及随后的分隔符
    func strippingCameraPrefix(from text: String) -> String {
        guard !cameraName.isEmpty, text.hasPrefix(cameraName) else { return text }
        var rest = String(text.dropFirst(cameraName.count))
        for separator in [" · ", "·", "：", ":", " "] {
            if rest.hasPrefix(separator) {
                rest = String(rest.dropFirst(separator.count))
                break
            }
        }
        return rest.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - 风格缩略图条（原生相册「风格」式：实时缩略图、居中选中、圆点指示）

/// 每个胶片/风格用当前照片（编辑页）或取景帧（拍摄页）实时生成小缩略图，
/// 名称在上方、底部圆点指示，滑动居中选择，液态玻璃底。
/// 收藏（星标/长按切换，UserDefaults 存 stock id）排在最前面。
struct StyleThumbnailStrip: View, Equatable {
    @Binding var stock: FilmStock
    var adj: FilmAdjustments
    var cubeCache: [String: CubeLUT]
    /// 缩略图底图（编辑页=当前照片，拍摄页=取景帧快照）；nil 时渐变占位
    var baseImage: CIImage?
    /// 兜底原图（编辑页预览图）：缩略图未生成/生成失败时
    /// 先显示原图，绝不灰格（续批六十八）
    var fallbackImage: UIImage? = nil
    /// 底图刷新令牌（编辑页换图时 +1，重新生成缩略图）
    var refreshToken: Int = 0
    /// 「自定义」按钮回调（打开二维调色板）；nil 时不显示
    var onCustomize: (() -> Void)? = nil
    /// 点选回调（续批七十三）：点已选中的同一款也回调，
    /// 编辑页据此恢复强度/关原片，防选了预览没变
    var onSelect: (() -> Void)? = nil
    /// 拍摄页预缓存模式：直接取 StyleThumbnailCache，不现算（编辑页关）
    var precache: Bool = false
    /// 编辑页紧凑模式：标题/缩略图/圆点整体收缩，面板不压图片
    var compact: Bool = false
    /// 大标题写模拟机型名（编辑页：方框下已有风格类型名，不重复）
    var bigTitleUsesCameraName: Bool = false

    @State private var thumbnails: [String: UIImage] = [:]
    /// 已滚到的风格 id：相机条/外部改 stock 时风格条跟随居中；
    /// 本条点选时先记下再改 stock，onChange 见同 id 不重复滚，
    /// 两条横滑互相 scrollTo 不成环（scrollTo 本身不改选中）。
    @State private var lastScrolledStockID: String?
    /// 收藏状态源（与相机条/三级菜单共用同一实例，改动即时全界面刷新）
    @ObservedObject private var favorites = FavoriteStocksStore.shared

    /// 只比本条真正依赖的输入：强度/曝光等滑杆拖动（adj 全量变）
    /// 不再重建整条缩略图；选风格/调色板/LUT/底图变化同帧更新。
    /// 内部 @State 缩略图与收藏发布不受影响，照常刷新。
    static func == (lhs: StyleThumbnailStrip, rhs: StyleThumbnailStrip) -> Bool {
        lhs.stock == rhs.stock
            && lhs.adj.paletteTone == rhs.adj.paletteTone
            && lhs.adj.paletteColor == rhs.adj.paletteColor
            && lhs.cubeCache.count == rhs.cubeCache.count
            && lhs.cubeCache.allSatisfy { rhs.cubeCache[$0.key]?.id == $0.value.id }
            && lhs.baseImage === rhs.baseImage
            // fallbackImage 不参与比较：预览图每帧换新会让
            // 整条缩略图跟着重建（编辑卡顿来源之一）
            && lhs.refreshToken == rhs.refreshToken
            && lhs.precache == rhs.precache
            && lhs.compact == rhs.compact
            && lhs.bigTitleUsesCameraName == rhs.bigTitleUsesCameraName
            && (lhs.onCustomize == nil) == (rhs.onCustomize == nil)
            && (lhs.onSelect == nil) == (rhs.onSelect == nil)
    }

    /// 收藏置顶，其余保持原顺序
    private var orderedStocks: [FilmStock] {
        favorites.ordered(FilmStock.all)
    }

    private func toggleFavorite(_ item: FilmStock, proxy: ScrollViewProxy) {
        var nowFavorite = false
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
            nowFavorite = favorites.toggle(item.id)
        }
        Haptics.impact(.medium)
        // 收藏后滚到最前让用户亲眼看到置顶（此前只重排不滚动，
        // 视口停在原处，置顶发生在看不见的地方，像没生效）；
        // 取消收藏则滚回该风格本身，避免它跳走后找不到。
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                if nowFavorite, let first = orderedStocks.first {
                    proxy.scrollTo(first.id, anchor: .leading)
                } else {
                    proxy.scrollTo(item.id, anchor: .center)
                }
            }
        }
    }

    private var generationKey: String {
        // 预缓存也带 refreshToken：每次打开抽屉/面板 token 都 +1，
        // 任务必重跑补齐缩略图（旧版 key 不含 token，首次生成
        // 若落空就再不重试，第一次打开一片空白、交互后才有）
        // 带底图身份：底图后到/更换必重跑生成（旧版 key
        // 不含底图，首开底图暂缺重试耗尽后永不补=灰格）
        let baseKey = baseImage.map { String(ObjectIdentifier($0).hashValue) } ?? "nobase"
        // 编辑页也带 LUT 身份：LUT 后到必重生成（旧版不带，
        // 无 LUT 版/失败版被 key 钉死不再重试=灰格）
        let cubeKey = cubeCache.values.reduce(0) { $0 ^ $1.id.hashValue }
        return precache ? "precache-\(refreshToken)-\(baseKey)-" + "\(cubeKey)"
            : "\(refreshToken)-\(baseKey)-\(cubeKey)-\(Int(adj.paletteTone))-\(Int(adj.paletteColor))"
    }

    /// 大标题：编辑页写模拟机型名（类型名在方框下已有）；
    /// 拍摄页写风格名（相机名已在相机条出现，不重复）
    private var bigTitle: String {
        bigTitleUsesCameraName ? stock.cameraName : stock.name
    }

    var body: some View {
        let ordered = orderedStocks
        return VStack(spacing: compact ? 6 : 10) {
            // 名称在上方（原生式），固定高度防跳动/重合
            VStack(spacing: 2) {
                Text(bigTitle)
                    .font(compact ? .subheadline.bold() : .headline)
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .id(bigTitle)
                    .transition(.opacity)
                Text(stock.noteWithoutCameraPrefix.isEmpty
                     ? " " : stock.noteWithoutCameraPrefix)
                    .font(.caption2).foregroundStyle(Color.appPrimaryText.opacity(0.55))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .id(stock.id)
                    .transition(.opacity)
            }
            .frame(height: compact ? 32 : 38)
            .animation(.tapSelect, value: stock.id)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: compact ? 9 : 12) {
                        ForEach(ordered) { item in
                            thumbnail(for: item, proxy: proxy)
                                .id(item.id)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 4)
                }
                .onAppear {
                    lastScrolledStockID = stock.id
                    proxy.scrollTo(stock.id, anchor: .center)
                }
                // 相机条选了别的相机/风格（stock 外部变化）时，
                // 风格条跟随滚到新选中项居中（双向同步的这一向）
                .onChange(of: stock.id) { _, newID in
                    guard lastScrolledStockID != newID else { return }
                    lastScrolledStockID = newID
                    withAnimation(.tapSelect) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
            .frame(height: compact ? 76 : 92)

            // 底部圆点指示（选中点平滑放大/变亮）
            HStack(spacing: 6) {
                ForEach(ordered) { item in
                    Circle()
                        .fill(stock.id == item.id ? Color.appPrimaryText : Color.appFill.opacity(0.3))
                        .frame(width: stock.id == item.id ? 7 : 5,
                               height: stock.id == item.id ? 7 : 5)
                }
            }
            .frame(height: compact ? 7 : 8)
            .animation(.tapSelect, value: stock.id)

            if let onCustomize {
                Button {
                    Haptics.impact(.light)
                    onCustomize()
                } label: {
                    Text("自定义")
                        .font(compact ? .footnote.bold() : .subheadline.bold())
                        .foregroundStyle(Color.appPrimaryText)
                        .padding(.horizontal, compact ? 18 : 22)
                        .padding(.vertical, compact ? 6 : 8)
                        .liquidGlass(cornerRadius: 999, interactive: true)
                }
            }
        }
        .onAppear { seedPlainThumbnails() }
        .onChange(of: refreshToken) { _, _ in seedPlainThumbnails() }
        .task(id: generationKey) { await generateThumbnails() }
    }

    /// 首帧垫图（续批四十一）：预缓存优先，缺失垫无滤镜
    /// 底图，底图渲染也失败时垫固定样片原图——永不灰格；
    /// 风格渲染回来逐款覆盖垫图
    private func seedPlainThumbnails() {
        if precache, thumbnails.isEmpty {
            thumbnails = StyleThumbnailCache.shared.cachedImages()
        }
        guard thumbnails.count < FilmStock.all.count else { return }
        let seedBase = precache
            ? (FixedSample.primary ?? baseImage) : baseImage
        // 垫图只取已缓存版：打开动画期间主线程不做 CI 渲染；
        // 未缓存时后台渲染回来再补缺失格（风格图通常先到）
        if let plain = seedBase.flatMap({
            StyleThumbnailCache.cachedPlainThumbnail(baseImage: $0)
        }) ?? fallbackImage {
            fillMissingThumbnails(with: plain)
            return
        }
        guard let seedBase else {
            if let plain = FixedSample.primaryUIImage {
                fillMissingThumbnails(with: plain)
            }
            return
        }
        Task.detached(priority: .utility) {
            guard let plain = StyleThumbnailCache.plainThumbnail(
                baseImage: seedBase) else { return }
            await MainActor.run { fillMissingThumbnails(with: plain) }
        }
    }

    /// 只补缺失格且确有变化才写 @State，避免整条缩略图
    /// 因同值合并反复重建（抽屉打开/滚动卡顿来源）
    private func fillMissingThumbnails(with plain: UIImage) {
        let missing = FilmStock.all.filter { thumbnails[$0.id] == nil }
        guard !missing.isEmpty else { return }
        var next = thumbnails
        for item in missing { next[item.id] = plain }
        thumbnails = next
    }

    private func mergeThumbnailsIfChanged(_ newImages: [String: UIImage]) {
        guard newImages.contains(where: {
            thumbnails[$0.key] !== $0.value
        }) else { return }
        thumbnails.merge(newImages) { _, new in new }
    }

    private func thumbnail(for item: FilmStock, proxy: ScrollViewProxy) -> some View {
        let selected = stock.id == item.id
        let isFavorite = favorites.contains(item.id)
        return ZStack(alignment: .topLeading) {
            Button {
                // 点选即生效：直接写 stock，取景预览下一帧就换影调；
                // 不再用滚动位置反推选中，避免滑动吸附把选择顶回去（看似没作用）
                // 先记已滚 id，onChange(stock.id) 见同 id 跳过，
                // 不与这里的 scrollTo 叠加成两次滚动
                lastScrolledStockID = item.id
                withAnimation(.tapSelect) { stock = item }
                onSelect?()
                Haptics.impact(.light)
                withAnimation(.tapSelect) {
                    proxy.scrollTo(item.id, anchor: .center)
                }
            } label: {
                VStack(spacing: compact ? 4 : 5) {
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let image = thumbnails[item.id]
                                ?? fallbackImage
                                ?? FixedSample.primaryUIImage {
                                Image(uiImage: image)
                                    .resizable().scaledToFill()
                            } else {
                                LinearGradient(
                                    colors: item.isMonochrome
                                        ? [.white, .gray]
                                        : [Color.appFill.opacity(0.35), Color.appFill.opacity(0.12)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)
                            }
                        }
                        .frame(width: compact ? 50 : 60,
                               height: compact ? 50 : 60)
                        .clipShape(RoundedRectangle(cornerRadius: compact ? 12 : 14,
                                                    style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: compact ? 12 : 14,
                                             style: .continuous)
                                .strokeBorder(selected ? Color.sunset : .white.opacity(0.25),
                                              lineWidth: selected ? 2.5 : 1))
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: compact ? 15 : 17, weight: .bold))
                                .foregroundStyle(.white, Color.sunset) // 橙底白勾（续批七十四），浅色模式不再黑底黑勾
                                .offset(x: 5, y: -5)
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                        }
                    }
                    Text(item.name)
                        .font(.caption2.weight(selected ? .bold : .regular))
                        .foregroundStyle(selected ? Color.appPrimaryText : Color.appPrimaryText.opacity(0.65))
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .frame(width: compact ? 58 : 68, height: 14)
                }
                .opacity(selected ? 1 : 0.8)
                .scaleEffect(selected ? 1 : 0.97)
                .animation(.tapSelect, value: selected)
            }
            .accessibilityLabel(item.name)
            .accessibilityValue(selected ? "已选" : "")
            .onLongPressGesture(minimumDuration: 0.45) {
                toggleFavorite(item, proxy: proxy)
            }

            // 星标不常显：长按收藏后才出现星标（置顶标识），
            // 再长按取消收藏星标消失；不占点按热区、不挡缩略图
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.sunset)
                    .frame(width: 24, height: 24)
                    .background(.black.opacity(0.45), in: Circle())
                    .offset(x: -5, y: -5)
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
                    .accessibilityLabel("已收藏 \(item.name)，长按取消")
            }
        }
    }

    /// 缩略图来源：拍摄页先取预缓存（齐全直接用，不现算），
    /// 缺失才后台补生成并回填缓存；编辑页按当前照片现生成。
    /// 首次打开若预热还没跑完/底图暂缺，短暂等待后重试几轮，
    /// 不再一片空白等用户交互（任务被新 token 取代时即停）。
    private func generateThumbnails() async {
        for attempt in 0..<8 {
            if Task.isCancelled { return }
            if precache {
                StyleThumbnailCache.shared.prepare(cubeCount: cubeCache.count)
                let cached = StyleThumbnailCache.shared.cachedImages()
                mergeThumbnailsIfChanged(cached)
                if StyleThumbnailCache.shared.isComplete { return }
            }
            // 拍摄页固定样片（缺失时退回取景帧快照）；编辑页用当前照片
            guard let renderBase = precache
                    ? (FixedSample.primary ?? baseImage) : baseImage else {
                // 底图后到也重试（编辑页同理），不耗尽即弃
                if attempt < 7 {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    continue
                }
                return
            }
            let token = refreshToken
            let currentAdj = adj
            let cache = cubeCache
            let useCache = precache
            let stocksToRender = useCache
                ? FilmStock.all.filter {
                    StyleThumbnailCache.shared.cachedImages()[$0.id] == nil }
                : FilmStock.all
            if stocksToRender.isEmpty {
                if useCache {
                    mergeThumbnailsIfChanged(StyleThumbnailCache.shared.cachedImages())
                }
                return
            }
            // 缩略图降为 utility：不与编辑预览渲染抢 GPU
            // （续批七十三编辑整体卡顿）
            let rendered: [String: UIImage] = await Task.detached(priority: .utility) {
                StyleThumbnailCache.render(baseImage: renderBase, stocks: stocksToRender,
                                           adj: currentAdj, cubeCache: cache)
            }.value
            if useCache {
                if !rendered.isEmpty {
                    StyleThumbnailCache.shared.store(rendered)
                }
                mergeThumbnailsIfChanged(StyleThumbnailCache.shared.cachedImages())
                if StyleThumbnailCache.shared.isComplete { return }
                // 仍有缺失（预热并发/LUT 后到清缓存等）：等一拍再补
                if attempt < 7 {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    continue
                }
                return
            } else {
                // 底图已刷新则丢弃旧结果，避免串图
                guard token == refreshToken else { return }
                if !rendered.isEmpty {
                    // 合并而非整表替换：单轮部分成功不抹掉
                    // 已有垫图/已生成图，缺失款继续重试补齐
                    mergeThumbnailsIfChanged(rendered)
                    if thumbnails.count >= FilmStock.all.count {
                        return
                    }
                }
                if attempt < 7 {
                    seedPlainThumbnails()
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    continue
                }
                seedPlainThumbnails()
                return
            }
        }
    }
}

// MARK: - 样片对比（整页上原始 / 下效果，三预设对应全）

/// 六点面板「样片」整页：固定样片图（SampleA，Fu 指定图）上半页
/// 原始图、下半页效果图，上下等高、图片完整显示居中、留空均衡。
/// 三预设对应全：原生 = 原始图对原生效果（原片 + 锐化）；
/// 油润 = 原始图对无锐化油润（原片不加锐化）；胶片 = 原始图对
/// 当前相机当前风格，相机条 + 风格条补全，全部风格可达。页内可切三预设预览对应效果，不改变当前拍摄预设；
/// 胶片页选相机/风格回写拍摄页（与此前一致）。
struct CameraSampleSheet: View {
    @Binding var stock: FilmStock
    var adj: FilmAdjustments
    var cubeCache: [String: CubeLUT]
    @Environment(\.dismiss) private var dismiss
    @State private var filteredImage: UIImage?
    @State private var isRendering = true
    /// 页内预览的预设（打开时 = 当前拍摄预设，页内切换只预览）
    @State private var sampleMode: SampleMode

    enum SampleMode: String, CaseIterable, Identifiable {
        case native = "原生", oily = "油润", film = "胶片"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .native: return "sun.max.fill"
            case .oily: return "drop.fill"
            case .film: return "film"
            }
        }
    }

    init(stock: Binding<FilmStock>, adj: FilmAdjustments,
         cubeCache: [String: CubeLUT]) {
        _stock = stock
        self.adj = adj
        self.cubeCache = cubeCache
        // 打开即对应当前预设：原片+锐化=原生，原片无锐化=油润，
        // 非原片=胶片（当前相机当前风格）
        _sampleMode = State(initialValue: adj.originalMode
            ? (adj.sharpeningEnabled ? .native : .oily) : .film)
    }

    /// 切预设/相机/风格/强度/锐化/LUT 后重新渲染下半页
    private var renderKey: String {
        "\(sampleMode.rawValue)|\(stock.id)"
            + "|\(stock.cubeName.flatMap { cubeCache[$0]?.id } ?? "-")|fixed"
            + "|\(adj.strength)|\(adj.sharpeningEnabled)"
    }

    private var headerTitle: String {
        switch sampleMode {
        case .native: return "原生样片"
        case .oily: return "油润样片"
        case .film: return "\(stock.cameraName) 样片"
        }
    }

    private var headerSubtitle: String {
        switch sampleMode {
        case .native: return "上原始 · 下原生效果（原片 + 锐化，HDR 直出）"
        case .oily: return "上原始 · 下油润效果（无锐化，油润自然）"
        case .film: return "上原始 · 下\(stock.cameraName) · \(stock.name)，强度跟随当前模拟强度"
        }
    }

    private var effectTitle: String {
        switch sampleMode {
        case .native: return "原生效果"
        case .oily: return "油润效果（无锐化）"
        case .film: return "\(stock.cameraName) · \(stock.name)"
        }
    }

    var body: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()
            VStack(spacing: 10) {
                header
                presetStrip
                if sampleMode == .film {
                    cameraStrip
                    styleStrip
                }
                // 整页上下对比：上原始、下效果，各占一半等高，
                // 图片完整显示居中，上下留空均衡
                VStack(spacing: 10) {
                    samplePane(title: "原始",
                               image: FixedSample.primaryUIImage)
                    samplePane(title: effectTitle,
                               image: filteredImage)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)
            }
            .padding(.top, 14)
            .padding(.bottom, 14)
            .animation(.tapSelect, value: sampleMode)
        }
        .appAppearance()
        .task(id: renderKey) { await renderSamples() }
    }

    /// 半页样片：标题 + 图片居中完整显示（scaledToFit 不裁切）
    private func samplePane(title: String, image: UIImage?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.bold()).foregroundStyle(Color.appPrimaryText)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(height: 20, alignment: .leading)
                .id(title)
                .transition(.opacity)
            ZStack {
                Color.appFill.opacity(0.06)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: .center)
                        // 新渲染图到达时淡入替换，不硬切
                        .id(ObjectIdentifier(image))
                        .transition(.opacity)
                } else if isRendering {
                    ProgressView().tint(Color.appPrimaryText)
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(Color.appPrimaryText.opacity(0.35))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.tapSelect, value: title)
        .accessibilityLabel("样片 \(title)")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headerTitle)
                    .font(.title2.bold()).foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .id(headerTitle)
                    .transition(.opacity)
                Text(headerSubtitle)
                    .font(.caption).foregroundStyle(Color.appPrimaryText.opacity(0.6))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .id(headerSubtitle)
                    .transition(.opacity)
            }
            .animation(.tapSelect, value: headerTitle)
            Spacer(minLength: 8)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.appPrimaryText)
                    .frame(width: ButtonSize.compact, height: ButtonSize.compact)
                    .liquidGlass(cornerRadius: 999, interactive: true)
            }
            .accessibilityLabel("关闭样片")
        }
        .padding(.horizontal, 16)
    }

    /// 三预设切换（页内预览对应效果，不改变当前拍摄预设）
    private var presetStrip: some View {
        HStack(spacing: 8) {
            ForEach(SampleMode.allCases) { mode in
                let selected = sampleMode == mode
                Button {
                    withAnimation(.tapSelect) { sampleMode = mode }
                    Haptics.impact(.light)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: mode.icon)
                            .font(.system(size: 16, weight: .semibold))
                        Text(mode.rawValue).font(.subheadline.bold())
                    }
                    .foregroundStyle(selected ? AppTheme.onAccent : Color.appPrimaryText)
                    .frame(maxWidth: .infinity).padding(.vertical, 9)
                    .liquidGlass(cornerRadius: 999, interactive: true,
                                        tint: selected ? Color.sunset : nil)
                    .overlay(Capsule().strokeBorder(
                        selected ? Color.sunset.opacity(0.65) : Color.appFill.opacity(0.2),
                        lineWidth: 1))
                    .contentShape(Capsule())
                }
                .animation(.tapSelect, value: selected)
                .accessibilityLabel("样片预设 \(mode.rawValue)")
                .accessibilityValue(selected ? "当前" : "")
            }
        }
        .padding(.horizontal, 16)
    }

    /// 相机横滑条：切相机样片跟随（与六点面板相机条同一阵容）
    private var cameraStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FilmStock.cameras) { cameraItem in
                        let selected = stock.cameraID == cameraItem.id
                        Button {
                            withAnimation(.tapSelect) {
                                if let first = FilmStock.stocks(
                                    forCamera: cameraItem.id).first {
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
                                Text(cameraItem.name)
                                    .font(.subheadline.bold())
                                    .lineLimit(1)
                            }
                            .foregroundStyle(selected ? AppTheme.onAccent : Color.appPrimaryText)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            // 长按不出现框中框（续批四十）：
                            // 横滑条按钮不用 interactive 玻璃
                            // 的触摸形变高光，滑动功能不变
                            .liquidGlass(cornerRadius: 999, interactive: false,
                                        tint: selected ? Color.sunset : nil)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(cameraItem.id)
                        .animation(.tapSelect, value: selected)
                        .accessibilityLabel(cameraItem.name)
                        .accessibilityValue(selected ? "当前" : "")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 2)
            }
            .onAppear { proxy.scrollTo(stock.cameraID, anchor: .center) }
            // 风格条/外部改了相机时相机条跟随居中（双向同步）
            .onChange(of: stock.cameraID) { _, newID in
                withAnimation(.tapSelect) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
        .transition(.opacity.combined(with: .offset(y: -10)))
    }

    /// 风格横滑条：当前相机全部风格可达（阵容跟随 FilmStock，
    /// 不硬编码），点选即渲染对应风格并回写拍摄页
    private var styleStrip: some View {
        let styles = FilmStock.stocks(forCamera: stock.cameraID)
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if styles.isEmpty {
                        // 导入 LUT：无内置风格条，显示当前导入名占位
                        Text(stock.name)
                            .font(.subheadline.bold()).foregroundStyle(AppTheme.onAccent)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .liquidGlass(cornerRadius: 999, interactive: true, tint: Color.sunset)
                    }
                    ForEach(styles) { item in
                        let selected = stock.id == item.id
                        Button {
                            withAnimation(.tapSelect) { stock = item }
                            Haptics.impact(.light)
                            withAnimation(.tapSelect) {
                                proxy.scrollTo(item.id, anchor: .center)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 16, weight: .bold))
                                        .transition(.scale(scale: 0.4)
                                            .combined(with: .opacity))
                                }
                                Text(item.name)
                                    .font(.subheadline.bold())
                                    .lineLimit(1)
                            }
                            .foregroundStyle(selected ? AppTheme.onAccent : Color.appPrimaryText)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .liquidGlass(cornerRadius: 999, interactive: true,
                                        tint: selected ? Color.sunset : nil)
                            .contentShape(Capsule())
                        }
                        .id(item.id)
                        .animation(.tapSelect, value: selected)
                        .accessibilityLabel(item.name)
                        .accessibilityValue(selected ? "当前" : "")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 2)
            }
            .onAppear { proxy.scrollTo(stock.id, anchor: .center) }
            .onChange(of: stock.id) { _, newID in
                withAnimation(.tapSelect) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
        .transition(.opacity.combined(with: .offset(y: -10)))
    }

    /// 效果渲染：原生 = 原片 + 锐化；油润 = 原片无锐化；
    /// 胶片 = 当前相机当前风格（锐化跟随当前开关，默认关）。
    /// 颗粒/暗角/漏光/水印关，曝光对比饱和归零，公平对比。
    private func renderSamples() async {
        let stocks = [stock]
        let cache = cubeCache
        let base = FixedSample.primary
        var sampleAdj = adj
        switch sampleMode {
        case .native:
            sampleAdj.originalMode = true
            sampleAdj.sharpeningEnabled = true
        case .oily:
            sampleAdj.originalMode = true
            sampleAdj.sharpeningEnabled = false
        case .film:
            sampleAdj.originalMode = false
            // 锐化跟随当前开关（胶片默认关，用户手动开则样片同步）
            sampleAdj.sharpeningEnabled = adj.sharpeningEnabled
        }
        sampleAdj.grainEnabled = false
        sampleAdj.vignette = 0
        sampleAdj.lightLeak = 0
        sampleAdj.halation = 0
        sampleAdj.exposure = 0
        sampleAdj.contrast = 1
        sampleAdj.saturation = 1
        sampleAdj.paletteTone = 0
        sampleAdj.paletteColor = 0
        sampleAdj.aperture = 16
        sampleAdj.texture = .standard
        sampleAdj.markStyle = .off
        sampleAdj.clarity = 0
        sampleAdj.grainSize = 0.5
        sampleAdj.textureIntensity = 0
        sampleAdj.softSkinIntensity = 0
        sampleAdj.glowIntensity = 0
        sampleAdj.paletteIntensity = 100
        isRendering = true
        let rendered: [String: UIImage] = await Task.detached(
            priority: .userInitiated) {
            Self.render(baseImage: base, stocks: stocks,
                        adj: sampleAdj, cubeCache: cache)
        }.value
        guard !Task.isCancelled else { return }
        if let image = rendered[stocks[0].id] {
            withAnimation(.tapSelect) { filteredImage = image }
        }
        isRendering = false
    }

    /// 底图中心裁 4:3、降采样到 720px 宽后逐风格过管线
    private static func render(baseImage: CIImage?, stocks: [FilmStock],
                               adj: FilmAdjustments,
                               cubeCache: [String: CubeLUT]) -> [String: UIImage] {
        var image = baseImage ?? syntheticTestImage()
        let extent = image.extent
        guard extent.width > 0, extent.height > 0,
              extent.width.isFinite, extent.height.isFinite else { return [:] }
        let targetAspect: CGFloat = 4 / 3
        let cropWidth = min(extent.width, extent.height * targetAspect)
        let cropHeight = cropWidth / targetAspect
        image = image.cropped(to: CGRect(
            x: extent.midX - cropWidth / 2, y: extent.midY - cropHeight / 2,
            width: cropWidth, height: cropHeight))
        if cropWidth > 720 {
            let scale = 720 / cropWidth
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        var result: [String: UIImage] = [:]
        for item in stocks {
            let lut = item.cubeName.flatMap { cubeCache[$0] }
            var processed = FilmProcessor.shared.process(
                image, stock: item, adj: adj, cubeLUT: lut, seed: 7)
            if let cg = FilmProcessor.shared.context.createCGImage(
                processed, from: processed.extent) {
                result[item.id] = UIImage(cgImage: cg)
            }
        }
        return result
    }

    /// 合成彩色测试图：蓝天/太阳/远山/绿地/红房子/肤色圆/底部色条，
    /// 常用色都占一块，风格差异一眼可辨（取景帧抓不到时用）
    private static func syntheticTestImage() -> CIImage {
        let size = CGSize(width: 720, height: 540)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let uiImage = UIGraphicsImageRenderer(size: size, format: format)
            .image { _ in
                // 天空：深蔚到浅蓝横条渐变
                for i in 0..<30 {
                    let t = CGFloat(i) / 29
                    UIColor(red: 0.10 + 0.55 * t, green: 0.32 + 0.48 * t,
                            blue: 0.85 - 0.05 * t, alpha: 1).setFill()
                    UIRectFill(CGRect(x: 0, y: CGFloat(i) * 10,
                                      width: 720, height: 11))
                }
                // 太阳
                UIColor(red: 1.0, green: 0.62, blue: 0.18, alpha: 1).setFill()
                UIBezierPath(ovalIn: CGRect(x: 560, y: 42,
                                            width: 92, height: 92)).fill()
                // 远山
                UIColor(red: 0.30, green: 0.38, blue: 0.52, alpha: 1).setFill()
                let mountains = UIBezierPath()
                mountains.move(to: CGPoint(x: 0, y: 300))
                mountains.addLine(to: CGPoint(x: 170, y: 150))
                mountains.addLine(to: CGPoint(x: 320, y: 300))
                mountains.addLine(to: CGPoint(x: 470, y: 175))
                mountains.addLine(to: CGPoint(x: 620, y: 300))
                mountains.addLine(to: CGPoint(x: 720, y: 225))
                mountains.addLine(to: CGPoint(x: 720, y: 300))
                mountains.close()
                mountains.fill()
                // 绿地
                for i in 0..<18 {
                    let t = CGFloat(i) / 17
                    UIColor(red: 0.16 + 0.20 * t, green: 0.52 - 0.10 * t,
                            blue: 0.20, alpha: 1).setFill()
                    UIRectFill(CGRect(x: 0, y: 300 + CGFloat(i) * 10,
                                      width: 720, height: 11))
                }
                // 红房子 + 白门窗
                UIColor(red: 0.78, green: 0.20, blue: 0.14, alpha: 1).setFill()
                UIRectFill(CGRect(x: 440, y: 330, width: 180, height: 120))
                UIColor(red: 0.42, green: 0.16, blue: 0.10, alpha: 1).setFill()
                let roof = UIBezierPath()
                roof.move(to: CGPoint(x: 425, y: 330))
                roof.addLine(to: CGPoint(x: 530, y: 262))
                roof.addLine(to: CGPoint(x: 635, y: 330))
                roof.close()
                roof.fill()
                UIColor.white.setFill()
                UIRectFill(CGRect(x: 505, y: 380, width: 48, height: 70))
                UIRectFill(CGRect(x: 462, y: 352, width: 36, height: 36))
                UIRectFill(CGRect(x: 566, y: 352, width: 36, height: 36))
                // 肤色圆 + 青色肩部（看肤色与中性色）
                UIColor(red: 0.10, green: 0.55, blue: 0.58, alpha: 1).setFill()
                UIBezierPath(ovalIn: CGRect(x: 92, y: 392,
                                            width: 176, height: 96)).fill()
                UIColor(red: 0.96, green: 0.76, blue: 0.62, alpha: 1).setFill()
                UIBezierPath(ovalIn: CGRect(x: 128, y: 282,
                                            width: 104, height: 124)).fill()
                UIColor(red: 0.16, green: 0.10, blue: 0.08, alpha: 1).setFill()
                UIBezierPath(ovalIn: CGRect(x: 124, y: 268,
                                            width: 112, height: 52)).fill()
                // 底部色条：红橙黄绿青蓝品红灰白黑
                let bars: [UIColor] = [
                    UIColor(red: 0.90, green: 0.12, blue: 0.12, alpha: 1),
                    UIColor(red: 0.98, green: 0.55, blue: 0.10, alpha: 1),
                    UIColor(red: 0.98, green: 0.85, blue: 0.15, alpha: 1),
                    UIColor(red: 0.15, green: 0.72, blue: 0.28, alpha: 1),
                    UIColor(red: 0.10, green: 0.75, blue: 0.85, alpha: 1),
                    UIColor(red: 0.12, green: 0.30, blue: 0.90, alpha: 1),
                    UIColor(red: 0.85, green: 0.20, blue: 0.70, alpha: 1),
                    UIColor(white: 0.50, alpha: 1),
                    UIColor.white,
                    UIColor.black,
                ]
                let barWidth = 720 / CGFloat(bars.count)
                for (index, color) in bars.enumerated() {
                    color.setFill()
                    UIRectFill(CGRect(x: CGFloat(index) * barWidth, y: 480,
                                      width: barWidth + 1, height: 60))
                }
            }
        if let ci = CIImage(image: uiImage) { return ci }
        return CIImage(color: CIColor(red: 0.20, green: 0.50, blue: 0.80))
            .cropped(to: CGRect(x: 0, y: 0, width: 720, height: 540))
    }
}

// MARK: - 「自定义」二维调色板（原生摄影风格）

/// 正方形点阵渐变板拖动圆点调色调（纵轴）/颜色（横轴），
/// 顶部胶囊显示 色调/颜色/调色板 数值，底部 - 刻度 + 调强度。
/// 板面等比例缩小为正方形居中（不再横向拉长），拖动映射到整个板面。
/// 调色板点阵（静态内容，Equatable 后拖动时整棵跳过）
struct PaletteDotGridView: View, Equatable {
    var body: some View {
        Canvas { context, canvasSize in
            let insetX: CGFloat = 6
            let insetY: CGFloat = 6
            let cols = 11, rows = 11
            let stepX = (canvasSize.width - insetX * 2) / CGFloat(cols)
            let stepY = (canvasSize.height - insetY * 2) / CGFloat(rows)
            for row in 0...rows {
                for col in 0...cols {
                    if (row == 0 || row == rows) && (col == 0 || col == cols) { continue }
                    let center = CGPoint(x: insetX + CGFloat(col) * stepX,
                                         y: insetY + CGFloat(row) * stepY)
                    let rect = CGRect(x: center.x - 1.75, y: center.y - 1.75,
                                      width: 3.5, height: 3.5)
                    context.fill(Path(ellipseIn: rect),
                                 with: .color(.white.opacity(0.75)))
                }
            }
        }
    }
}

struct PalettePadView: View, Equatable {
    @Binding var adj: FilmAdjustments
    /// 拖动开始/结束（编辑页小图实时渲染，续批七十二）；
    /// 拍摄页不传、行为不变。Equatable 不比回调
    var onEditingChanged: ((Bool) -> Void)? = nil

    /// 只比调色板三值：其它参数滑杆拖动时整棵跳过
    static func == (lhs: PalettePadView, rhs: PalettePadView) -> Bool {
        lhs.adj.paletteTone == rhs.adj.paletteTone
            && lhs.adj.paletteColor == rhs.adj.paletteColor
            && lhs.adj.paletteIntensity == rhs.adj.paletteIntensity
            && lhs.compact == rhs.compact
    }
    /// 编辑页紧凑模式：与风格/质感/调整面板统一高度内
    var compact: Bool = false

    /// 正方形板边长：等比例缩小，编辑页更紧凑
    private var padSide: CGFloat { compact ? 104 : 118 }

    var body: some View {
        VStack(spacing: compact ? 6 : 8) {
            // 顶部数值胶囊（紧凑单行，不溢出）
            HStack(spacing: 10) {
                valueLabel("色调", adj.paletteTone)
                valueLabel("颜色", adj.paletteColor)
                valueLabel("调色板", adj.paletteIntensity)
                Button {
                    withAnimation(.tapSelect) {
                        adj.paletteTone = 0
                        adj.paletteColor = 0
                        adj.paletteIntensity = 100
                    }
                    Haptics.impact(.medium)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.footnote.bold())
                        .foregroundStyle(Color.appPrimaryText.opacity(0.7))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("重置调色板")
            }
            .font(.footnote)
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 12)
            .frame(height: compact ? 28 : 30)
            .liquidGlass(cornerRadius: 999, interactive: true)

            pad

            // 底部 - 刻度 + 调强度（黄色刻度，原生式）
            HStack(spacing: 10) {
                Button {
                    withAnimation(.tapSelect) { adj.paletteIntensity = max(0, adj.paletteIntensity - 5) }
                } label: {
                    Image(systemName: "minus").font(.subheadline.bold())
                        .foregroundStyle(Color.appPrimaryText)
                        .frame(width: 28, height: 24).contentShape(Rectangle())
                }
                .accessibilityLabel("调色板强度减")
                GeometryReader { geo in
                    TickRowView(litCount: Int(adj.paletteIntensity / 5) + 1)
                        .equatable()
                        .frame(height: 20)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            onEditingChanged?(true)
                            let ratio = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                            let next = (ratio * 100).rounded()
                            if next != adj.paletteIntensity {
                                adj.paletteIntensity = next
                            }
                        }
                        .onEnded { _ in onEditingChanged?(false) })
                }
                .frame(height: 20)
                Button {
                    withAnimation(.tapSelect) { adj.paletteIntensity = min(100, adj.paletteIntensity + 5) }
                } label: {
                    Image(systemName: "plus").font(.subheadline.bold())
                        .foregroundStyle(Color.appPrimaryText)
                        .frame(width: 28, height: 24).contentShape(Rectangle())
                }
                .accessibilityLabel("调色板强度加")
            }
            .padding(.horizontal, 4)
        }
    }

    private func valueLabel(_ title: String, _ value: Double) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(Color.appPrimaryText.opacity(0.65))
            Text("\(Int(value.rounded()))")
                .fontWeight(.bold).monospacedDigit().foregroundStyle(Color.appPrimaryText)
        }
    }

    /// 正方形点阵渐变板：左浅灰、右暖橙、底部压黑（参考原生截图）。
    /// 板面正方形居中，圆点小巧，拖动位置映射到整个板面（边缘即极值）。
    private var pad: some View {
        GeometryReader { geo in
            let side = min(padSide, max(min(geo.size.width, geo.size.height), 1))
            let width = side
            let height = side
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(white: 0.78),
                                 Color(red: 0.98, green: 0.55, blue: 0.12)],
                        startPoint: .leading, endPoint: .trailing))
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(
                        colors: [.white.opacity(0.25), .clear, .black.opacity(0.88)],
                        startPoint: .top, endPoint: .bottom))
                // 点阵（静态 Equatable 子视图，拖动圆点时不重绘 100 个点）
                PaletteDotGridView().equatable()
                // 拖动圆点：横轴=颜色，纵轴=色调（上正下负），全板面映射
                Circle()
                    .fill(.white)
                    .frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
                    .position(x: (adj.paletteColor + 100) / 200 * width,
                              y: (100 - adj.paletteTone) / 200 * height)
            }
            .frame(width: width, height: height)
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.appPrimaryText.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 10, y: 5)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                onEditingChanged?(true)
                let x = min(max(value.location.x, 0), width)
                let y = min(max(value.location.y, 0), height)
                // 量化值没变不写 adj：避免同格内拖动反复触发
                // 全页重算与取景参数下发
                let nextColor = (x / width * 200 - 100).rounded()
                let nextTone = (100 - y / height * 200).rounded()
                if nextColor != adj.paletteColor {
                    adj.paletteColor = nextColor
                }
                if nextTone != adj.paletteTone {
                    adj.paletteTone = nextTone
                }
                }
                .onEnded { _ in onEditingChanged?(false) })
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .frame(height: padSide)
    }
}

// MARK: - 底部玻璃图标栏（原生相册编辑式：风格/质感/调整）

/// 液态玻璃胶囊底栏，选中项上方黄色小三角 + 高亮（参考原生截图）。
/// 编辑页整体收缩：图标/文字/内边距一并缩小，高度让给图片。
struct NativeEditTabBar: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var selection: EditPanelTab
    @State private var dragX: CGFloat?
    @State private var dragging = false

    static func == (lhs: NativeEditTabBar, rhs: NativeEditTabBar) -> Bool {
        lhs.selection == rhs.selection
    }

    var body: some View {
        // 续批七十三：与主界面模式胶囊同形式——一条
        // 288×48 轨道、只留文字、气泡在轨道内滑动，
        // 不再三段独立胶囊带图标。气泡高 36 防上下透字。
        let width: CGFloat = 288
        let item: CGFloat = 92
        let spacing: CGFloat = 2, pad: CGFloat = 4
        let step = item + spacing
        let tabs = EditPanelTab.allCases
        let centers = tabs.indices.map { pad + item / 2 + CGFloat($0) * step }
        let current = tabs.firstIndex(of: selection) ?? 0
        let bubbleWidth = item - 8
        return ZStack(alignment: .leading) {
            // 轨道透明玻璃（续批七十四）：旧黑 0.22 实底
            // 在浅色编辑页成不透明灰胶囊；改极淡填充+
            // 气泡透明液态玻璃，选中橙字清晰
            Capsule().fill(AppTheme.trackBacking)
                .overlay(Capsule().strokeBorder(
                    AppTheme.trackStroke, lineWidth: 1))
                .frame(width: width, height: 48)
            LiquidLensText(width: width, height: 48,
                           bubbleWidth: bubbleWidth, bubbleHeight: 38,
                           centerX: dragX ?? centers[current],
                           dragging: dragging, stretchX: 1.20) {
            HStack(spacing: spacing) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { i, tab in
                    Text(tab.label)
                        .font(.subheadline.bold())
                        .foregroundStyle(i == current
                                         ? AppTheme.accent(colorScheme)
                                         : Color.appPrimaryText.opacity(0.85))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(width: item, height: 40)
                        .accessibilityLabel(tab.label)
                        .accessibilityValue(i == current ? "当前" : "")
                }
            }
            .padding(pad)
            }
        }
        .frame(width: width, height: 48)
        .contentShape(Capsule())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                dragging = true
                let x = min(max(value.location.x, centers.first ?? 0),
                            centers.last ?? width)
                dragX = x
                let nearest = centers.indices.min {
                    abs(centers[$0] - x) < abs(centers[$1] - x)
                } ?? current
                if tabs[nearest] != selection {
                    selection = tabs[nearest]
                    Haptics.impact(.light)
                }
            }
            .onEnded { _ in
                dragging = false
                withAnimation(.spring(response: 0.35,
                                      dampingFraction: 0.85)) {
                    dragX = nil
                }
            })
        .frame(maxWidth: .infinity)
        .animation(.spring(response: 0.35, dampingFraction: 0.85),
                   value: selection)
    }
}
