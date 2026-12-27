import SwiftUI
import UIKit

// 液态玻璃与通用 UI 组件（续批三十自 ContentView 纯结构拆分，逻辑不变）

extension Color {
    /// 落日橙黄：与 App 图标落日同色（RGB 255,140,60），全界面统一选中色
    static let sunset = Color(red: 255 / 255, green: 140 / 255, blue: 60 / 255)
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
    /// 面板/菜单呼出收起（与玻璃形变同一节奏）
    static var panelSpring: Animation {
        .spring(response: 0.34, dampingFraction: 0.86)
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
    /// 底部面板（胶片抽屉/六点面板）：自底部上浮 + 淡入
    static var panelRise: AnyTransition {
        .asymmetric(
            insertion: .move(edge: .bottom).combined(with: .opacity)
                .combined(with: .scale(scale: 0.96, anchor: .bottom)),
            removal: .move(edge: .bottom).combined(with: .opacity))
    }
    /// 顶栏二级菜单：自顶栏下方展开 + 淡入，收起反向
    static var menuDrop: AnyTransition {
        .asymmetric(
            insertion: .scale(scale: 0.9, anchor: .top).combined(with: .opacity)
                .combined(with: .move(edge: .top)),
            removal: .scale(scale: 0.95, anchor: .top).combined(with: .opacity))
    }
    /// 居中浮层（引导/倒计时）：淡入 + 轻缩放
    static var fadeScale: AnyTransition {
        .scale(scale: 0.94).combined(with: .opacity)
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

struct LiquidGlassModifier: ViewModifier {
    var cornerRadius: CGFloat = 24
    /// 可交互玻璃（按钮/胶囊）：触摸时液态形变，iOS 26 原生手感
    var interactive: Bool = false
    /// 染色玻璃（选中/主操作）：落日橙 tint 的真玻璃，
    /// 不再实色填充盖住折射（续批二十四大玻璃）
    var tint: Color? = nil
    /// 透明玻璃（拖动放大气泡）：clear 折射最强、几乎不
    /// 染色不雾化，底下内容被透镜放大（续批二十七）
    var clearGlass: Bool = false
    @available(iOS 26.0, *)
    private func makeGlass() -> Glass {
        var glass: Glass = clearGlass ? .clear : .regular
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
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
                .background((tint ?? Color.clear).opacity(tint == nil ? 0 : 0.40),
                            in: RoundedRectangle(cornerRadius: cornerRadius,
                                                 style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(colors: [Color.appFill.opacity(0.45), Color.appFill.opacity(0.08),
                                                    Color.appFill.opacity(0.25)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        }
    }
}

/// 液态玻璃按钮组容器：iOS 26 GlassEffectContainer 让组内
/// 玻璃共享采样/形变过渡；只用于顶栏、底栏、相册/编辑
/// 顶底栏与浮层按钮组。spacing 取小值控制融合距离，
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

/// 大液态玻璃面（续批二十四）：顶/底 Dock、抽屉、菜单卡、
/// 编辑面板等大面积表面统一走这里——regular 大玻璃铺满整面，
/// 拍摄/编辑面恒深色 scheme（玻璃在取景/照片上恒深底白字，
/// 不随浅色外观变白雾看不清；设置/样片/版本页不走此面）。
/// 玻璃下只垫极轻暗层（黑 0.10，续批三十三由 0.38 降）保亮景
/// 白字可读，折射基本透取景画面，不再吃掉通透感成暗色磨砂卡。
struct LiquidGlassSurface<Content: View>: View {
    var cornerRadius: CGFloat = 32
    var tint: Color? = nil
    var interactive: Bool = false
    @ViewBuilder var content: Content
    var body: some View {
        content
            .environment(\.colorScheme, .dark)
            .background(Color.black.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: cornerRadius,
                                             style: .continuous))
            .liquidGlass(cornerRadius: cornerRadius,
                         interactive: interactive, tint: tint)
    }
}

extension View {
    /// 大玻璃面修饰版（Dock/抽屉/面板/菜单卡）
    func liquidGlassSurface(cornerRadius: CGFloat = 32,
                            tint: Color? = nil,
                            interactive: Bool = false) -> some View {
        LiquidGlassSurface(cornerRadius: cornerRadius, tint: tint,
                           interactive: interactive) { self }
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

/// 条件玻璃：enabled=选中走落日橙染色玻璃，未选中走普通玻璃，
/// 两态都是真玻璃（旧版选中实色盖玻璃已废）
struct GlassIfModifier: ViewModifier {
    var enabled: Bool
    var cornerRadius: CGFloat = 999
    func body(content: Content) -> some View {
        content.liquidGlass(cornerRadius: cornerRadius, interactive: true,
                            tint: enabled ? Color.sunset : nil)
    }
}

extension View {
    func liquidGlass(cornerRadius: CGFloat = 24, interactive: Bool = false,
                     tint: Color? = nil, clearGlass: Bool = false) -> some View {
        modifier(LiquidGlassModifier(cornerRadius: cornerRadius,
                                     interactive: interactive, tint: tint,
                                     clearGlass: clearGlass))
    }
    func glassMorphID(_ id: String?, in namespace: Namespace.ID) -> some View {
        modifier(GlassMorphModifier(id: id, namespace: namespace))
    }
    func liquidGlassIf(_ enabled: Bool, cornerRadius: CGFloat = 999) -> some View {
        modifier(GlassIfModifier(enabled: enabled, cornerRadius: cornerRadius))
    }
}

/// 拖动放大液态气泡（续批二十七，Fu 截图式）：按下选择器
/// thumb 展开成大号透明玻璃圆泡，clear 玻璃折射底下胶囊、
/// 泡内当前档标签放大显示（透镜感），边缘一圈色散高光；
/// 拖动跟手、松手收缩消失。旧系统降级磨玻璃+描边，
/// 放大标签仍在。纯视觉层不吃手势。
struct LiquidDragBubble: View {
    var diameter: CGFloat
    var label: String
    var fontSize: CGFloat
    var body: some View {
        ZStack {
            Color.clear
                .frame(width: diameter, height: diameter)
                .liquidGlass(cornerRadius: diameter / 2,
                             interactive: true, clearGlass: true)
            // 色散边缘：青/品红/黄低透明角向渐变描边，
            // 模拟透镜边缘的彩色折射光（截图气泡特征）
            Circle()
                .strokeBorder(
                    AngularGradient(
                        colors: [Color.cyan.opacity(0.28),
                                 Color(red:1,green:0,blue:1).opacity(0.18),
                                 Color.yellow.opacity(0.24),
                                 Color.cyan.opacity(0.28)],
                        center: .center),
                    lineWidth: 1.6)
                .frame(width: diameter, height: diameter)
            Circle()
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                .frame(width: diameter - 3, height: diameter - 3)
            Text(label)
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(Color.sunset)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: .black.opacity(0.2), radius: 12, y: 5)
        .allowsHitTesting(false)
    }
}

