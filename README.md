# 敲屏提醒（macOS 原生版）

到点了，选好的形象会从屏幕底部探出头来，用拳头“咚咚咚”敲你的屏幕：屏幕震动、Metal 碎玻璃裂纹、敲击声，直到你点「搞定」或「稍后再敲」。

本分支（`macos-native`）使用 **Swift + AppKit + SwiftUI + Metal + AVAudioEngine** 纯原生重写（macOS 13+）：
- **超轻量**：安装包约 4–5 MB，常驻菜单栏内存约 20 MB
- **零卡顿 120Hz**：精灵图一次上传 GPU，Metal 着色器完成碎玻璃折射/断面/色散/羽化/径向模糊，后台线程异步计算裂纹网与欧氏距离场，音频离线预合成零延迟播放
- **配置兼容**：沿用 `~/Library/Application Support/knock-reminder/config.json`，与 Electron 版无缝衔接

## 本地运行与打包

```bash
# 直接运行（加 --demo 启动后立刻敲一次）
swift run KnockReminder -- --demo

# 编译并打包 敲屏提醒.app 与 .dmg（产物在 dist/）
./scripts/build-app.sh 0.2.0
```

## 目录结构

```
Package.swift                             Swift Package 工程定义
scripts/build-app.sh                      编译、签名与 .dmg 打包脚本
Sources/KnockReminder/
  AppMain.swift                           应用入口、单实例检测、菜单栏常驻、预热
  ConfigStore.swift                       配置模型、JSON 持久化、SMAppService 开机自启
  Scheduler.swift                         定时调度（间隔/定点）、活跃时段、锁屏/休眠监听
  SoundEngine.swift                       AVAudioEngine 离线合成敲击与碎玻璃音效
  CrackGenerator.swift                    裂纹网生成、泛洪分割与 Felzenszwalb 欧氏距离场
  GlassRenderer.swift                     Metal (MTKView) 碎玻璃与形象着色器渲染、碎屑粒子
  OverlayWindow.swift                     透明全屏 NSPanel 浮层、120Hz 动画状态机与提醒卡片
  SettingsView.swift                      SwiftUI 原生设置窗口与提醒编辑器
  Resources/characters/whale-maid/        默认形象「鲸鱼娘」精灵图与时间轴
```

## 形象与授权

鲸鱼娘的角色原型是「溟月」（画师上善无形，CC BY-NC-SA 4.0），女仆版设计来自 ZipZipPipe。本程序**只能自用或免费分享，不得商用**，分发时需要保留署名。
