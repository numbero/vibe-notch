# Vibe Notch 构建脚本说明

本目录包含用于构建、打包和发布 Vibe Notch 应用的脚本工具。

## 脚本概览

| 脚本 | 用途 | 适用场景 |
|------|------|---------|
| `rebuild.sh` | 快速开发构建 | 开发调试、快速迭代 |
| `build-local.sh` | 本地安装打包 | 个人使用、手动安装 |
| `build.sh` | 正式签名构建 | 分发准备、公证前步骤 |
| `create-release.sh` | 完整发布流程 | GitHub 发布、网站更新 |
| `generate-keys.sh` | Sparkle 密钥生成 | 首次配置自动更新 |

---

## 详细说明

### 1. rebuild.sh - 快速开发构建

**用途**：开发过程中快速重新构建并启动应用，无需签名。

**使用方法**：
```bash
./scripts/rebuild.sh
```

**流程**：
1. 停止正在运行的应用实例
2. 使用 Debug 配置构建（无签名，速度最快）
3. 从 DerivedData 定位构建产物
4. 自动启动应用

**特点**：
- 构建速度快（约 10-30 秒）
- 无代码签名验证
- 适合开发调试阶段

---

### 2. build-local.sh - 本地安装打包

**用途**：将应用打包为 DMG 安装包，用于本地手动安装。

**使用方法**：
```bash
# 无签名模式（推荐，速度快）
./scripts/build-local.sh --unsigned

# 签名模式（需要有效证书）
./scripts/build-local.sh
```

**输出**：
- `releases/VibeNotch-Local-{版本号}.dmg`

**安装步骤**：
1. 打开 DMG 文件
2. 将 Vibe Notch 拖入 Applications 文件夹
3. 首次启动：右键点击 → 打开 → 打开

**特点**：
- 生成可安装的 DMG 文件
- 无签名版本首次启动需手动授权
- 不涉及公证流程

---

### 3. build.sh - 正式签名构建

**用途**：构建签名版本的应用，为公证和分发做准备。

**使用方法**：
```bash
./scripts/build.sh
```

**前置条件**：
- Apple Developer Program 会员资格
- Developer ID Application 签名证书

**流程**：
1. 清理旧构建产物
2. Archive 打包应用
3. 使用 Developer ID 签名
4. 导出签名后的应用

**输出**：
- `build/export/Vibe Notch.app`（已签名）

**下一步**：运行 `create-release.sh` 进行公证和发布

---

### 4. create-release.sh - 完整发布流程

**用途**：完成公证、创建 DMG、签名更新、发布到 GitHub。

**使用方法**：
```bash
./scripts/create-release.sh
```

**前置条件**：
- 已运行 `build.sh` 生成签名应用
- 已配置公证凭证（见下方说明）
- 已运行 `generate-keys.sh` 生成 Sparkle 密钥

**流程**：
1. **公证应用**：提交 Apple 公证，获取信任证书
2. **创建 DMG**：生成安装镜像文件
3. **公证 DMG**：对 DMG 进行公证
4. **Sparkle 签名**：为自动更新功能签名
5. **GitHub 发布**：上传到 GitHub Releases
6. **网站更新**：更新 appcast.xml 和下载链接

**公证凭证配置**：
```bash
# 创建 App 专用密码：https://appleid.apple.com
xcrun notarytool store-credentials "ClaudeIsland" \
    --apple-id "your@email.com" \
    --team-id "YOUR_TEAM_ID" \
    --password "xxxx-xxxx-xxxx-xxxx"
```

---

### 5. generate-keys.sh - Sparkle 密钥生成

**用途**：生成 EdDSA 密钥对，用于 Sparkle 自动更新的安全验证。

**使用方法**：
```bash
./scripts/generate-keys.sh
```

**注意事项**：
- **只需运行一次**，密钥生成后永久使用
- 私钥保存在 `.sparkle-keys/eddsa_private_key`，切勿提交到仓库
- 公钥需添加到 `Info.plist` 的 `SUPublicEDKey` 字段

**生成的文件**：
- `.sparkle-keys/eddsa_private_key`（私钥，600 权限）
- 公钥输出到终端（需手动复制到 Info.plist）

---

## 使用场景对照

| 场景 | 推荐脚本 |
|------|---------|
| 开发调试，快速验证修改 | `rebuild.sh` |
| 打包给自己使用 | `build-local.sh --unsigned` |
| 分发给朋友/团队（无公证） | `build-local.sh`（签名模式） |
| 正式发布到 GitHub | `build.sh` → `create-release.sh` |
| 首次配置自动更新 | `generate-keys.sh`（一次性） |

---

## 签名与公证说明

### 签名证书类型

| 证书类型 | 用途 | 获取方式 |
|---------|------|---------|
| Apple Development | 开发测试签名 | Xcode 自动配置 |
| Developer ID Application | 正式分发签名 | Apple Developer Console |

### 公证流程重要性

未公证的应用在用户首次打开时会显示 Gatekeeper 警告。公证后：
- 用户可直接双击打开
- 无需右键授权
- 系统信任验证通过

---

## 常见问题

**Q: `rebuild.sh` 构建失败？**
A: 确保项目已在 Xcode 中打开并完成初始化构建。

**Q: `build-local.sh` 找不到应用？**
A: 先在 Xcode 中成功构建一次，确保 DerivedData 存在。

**Q: 签名失败？**
A: 检查钥匙串中是否有 Developer ID Application 证书。

**Q: 公证失败？**
A: 查看日志：`xcrun notarytool log <submission-id> --keychain-profile "ClaudeIsland"`

**Q: 没有 Developer ID 证书？**
A: 需要 Apple Developer Program 会员资格（$99/年），在 [Developer Console](https://developer.apple.com/account/resources/certificates/list) 创建。