# ClassEcho iOS — 云编译仓库

这个目录是**独立的一次性构建仓库**，只用来在 GitHub Actions 的 `macos-14` runner 上
把 ClassEcho 的 SwiftUI 重写版编译成未签名 IPA。它不是原项目仓库，也不包含 Android 源码。

## 用法

### 1. 在 GitHub 上新建一个空仓库

打开 <https://github.com/new>，填仓库名（建议 `classecho-ios`），**Public**（Actions 免费额度够用），
不要勾选 "Add a README file"、不要选 .gitignore 和 license —— 需要一个完全空的仓库。

建好后复制它的地址，形如：

```
https://github.com/<你的用户名>/classecho-ios.git
```

### 2. 推上去

在**本目录**（`classecho-ios-build/`）里执行：

```bash
git remote add origin https://github.com/<你的用户名>/classecho-ios.git
git push -u origin main
```

推送时会弹窗要 GitHub 账号密码 —— **密码位置填 Personal Access Token**（不是登录密码）。
没有 token 就去 <https://github.com/settings/tokens/new> 生成一个，勾选 `repo` 权限。

### 3. 触发构建

推上去后 Actions 会因为 `push` 到 `main` 自动跑一次。也可以手动触发：

- 打开 `https://github.com/<你的用户名>/classecho-ios/actions`
- 左侧选 **build-unsigned-ipa**
- 右侧 **Run workflow** → **Run workflow**

### 4. 下载 IPA

构建约 3–5 分钟。跑完后：

- 进入这次 workflow 的页面
- 滚到底部 **Artifacts** → 点 `ClassEcho-unsigned-ipa` 下载 zip
- 解压得到 `ClassEcho-unsigned.ipa`

### 5. 装到 iPhone

IPA 是**未签名**的，用手机端签名工具重签安装：

- **TrollStore**：直接分享 IPA 进去，免证书永久有效
- **ESign / Feather / 全能签 / 爱思助手**：导入 IPA → 用自己的证书签名 → 安装

免费个人证书 7 天过期要重签；付费开发者证书 1 年。

## 内容

```
.github/workflows/build-unsigned-ipa.yml   macos-14 云编译 workflow
apk2ios/ClassEcho-iOS/
├── ClassEcho.xcodeproj/                    工程文件 + 共享 scheme
├── ClassEcho/*.swift                       14 个源文件，2279 行
├── ClassEcho/Info.plist                    麦克风/语音识别/后台音频权限
├── ClassEcho/Assets.xcassets/
├── Resources/knowledge/basic.json          原仓库 assets，零转换
├── Resources/knowledge-packs/*.json        26 个学科包，零转换
├── build_ipa.sh                            出未签名 IPA
└── README.md                               详细说明
```

## 构建失败时

workflow 页面会显示报错步骤。最可能的两种：

1. **`xcodebuild` 报 Swift 编译错误** —— 这是首次真机编译必然要过的一关，
   Windows 上没有 Swift 编译器所以之前只能做静态校验。把完整报错贴给 AI 改源码，
   改完 `git commit && git push` 再跑一次。
2. **找不到 `Payload/ClassEcho.app/ClassEcho`** —— 编译其实失败在更早的地方，
   往上翻日志找第一个 `error:`。

## 备选：本地 Mac

有 Mac 就更快，不用走 CI：

```bash
cd apk2ios/ClassEcho-iOS
bash build_ipa.sh          # 需要 Xcode 14+
```

或者双击 `ClassEcho.xcodeproj` 用 Xcode 打开，选中 iPhone，点 ▶ 直接真机调试。
