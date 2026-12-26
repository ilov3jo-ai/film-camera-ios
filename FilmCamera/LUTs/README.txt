把开源 .cube LUT 放到这个文件夹，命名如下即可自动替换对应胶片的近似曲线：
Portra400.cube / Gold200.cube / Ektar100.cube / Velvia.cube /
ClassicChrome.cube / TriX400.cube / CineStill800T.cube

来源与许可证：
- RawTherapee Film Simulation Collection（HaldCLUT，可用工具转 .cube）：CC BY-SA 4.0，需署名、相同方式共享。
- t3mujinpack：MIT。
放好后重新编译（推 GitHub 触发 Actions）即可。也可以装好 App 后，
用「文件」App 把 .cube 放进「我的 iPhone > 胶片相机 > LUTs」文件夹，重启 App 生效。
注意：用 XcodeGen 重新生成工程时 LUTs 会作为资源打包；手写 .xcodeproj 未包含此文件夹，
如需打包进 App，请在 Xcode 里把 LUTs 文件夹拖入工程并勾选 Copy items / Create folder references。
