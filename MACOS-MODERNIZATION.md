# TextMate 适配最新 macOS 评估报告

本文只做现状评估与优先级梳理，不涉及代码改动。下文假设的实施范围：最低系统版本 macOS 12.0，仅构建 arm64。本次复核对照了源码、SDK 27.2 头文件，以及本机 macOS 27.3 上的运行环境与已安装的 TextMate 2.0.23（2021-10-13 构建，架构为 x86_64 与 arm64 通用二进制，已公证）。

## 结论摘要

1. **确定的阻塞项只有构建与分发链**：`configure` 写死 `/usr/local`；`APP_MIN_OS` 为 10.12，低于 SDK 27.2 允许的最低部署目标 12.0；公证脚本仍调用已停止接受提交的 `altool`。本机缺少子模块、Homebrew 依赖与 `local.rave` 属于环境状态，不是仓库缺陷。
2. **初版列为高优先级的旧 API 在 macOS 27.3 上目前都还存在**：WebKit1 的 `WebView` 等类、`NSUserNotification`、AddressBook、`AuthorizationExecuteWithPrivileges` 符号、ExceptionHandling 框架均可加载；已安装 2021 版应用里的 `.qlgenerator` 仍被 LaunchServices 登记，`qlmanage -t` 能生成缩略图。它们属于弃用与未来移除风险，不是当前故障。
3. **优先级应改为「先能编译、能分发并建立回归基线，再按风险与成本迁移」**：WebKit1 迁移到 `WKWebView` 的工作量最大，且 `TextMate.system()` 的同步语义无法用 `WKScriptMessageHandler` 直接复刻；QuickLook 扩展受沙盒数据访问限制；两者都不适合作为第一个改造项。

## 已核实事实

- **部署目标**：`SDKSettings.json` 中 macosx 的 `MinimumDeploymentTarget` 为 `12.0`。用 clang 21 与 SDK 27.2 实测：`-mmacosx-version-min=10.12` 可编译链接，但产物 `minos` 被钳为 `11.0`，并出现 libc++ 警告「The selected platform is no longer supported by libc++」；改为 `12.0` 后 `minos` 为 `12.0`，无该警告。
- **编译与资源工具**：`default.rave` 的 `-fobjc-abi-version=3`、`-fobjc-arc`、`-std=c++2a`、`-fobjc-call-cxx-cdtors`、`-flto=thin`、`-Wl,-cache_path_lto`、`-Wl,-dead_strip` 在 clang 21 上均被接受，最小 Objective-C++ 程序可完成 LTO 链接。`Shared/PCH/prelude.m` 在 SDK 27.2、最低目标 12.0 下 `-fsyntax-only` 通过且无警告。`MainMenu.xib` 用 Xcode 27.2 的 `ibtool` 编译通过，只有两条布局提示。
- **运行时探针（macOS 27.3）**：加载 `WebKit.framework` 后 `WebView`、`WebFrame`、`WebScriptObject`、`WKWebView` 类均存在（`WebKitLegacy.framework` 位于 `WebKit.framework/Versions/A/Frameworks/` 内）；`NSUserNotification` 类存在；`AddressBook.framework` 可加载；`AuthorizationExecuteWithPrivileges` 符号存在；`ExceptionHandling.framework` 存在；`Gestalt` 返回 `27.3.0`，所以 `oak::os_major()` 等版本判断在 macOS 27 上仍得到正确结果。
- **QuickLook**：`lsregister -dump` 仍把已安装的 TextMate 登记为 `QLGenerator` 角色，委托给 `QuickLook/TextMateQL.qlgenerator`；对源码文件执行 `qlmanage -t` 成功生成缩略图，文字尺寸与左上角布局与 `generate.mm` 中 4pt 绘制代码一致。只验证了缩略图，预览面板与 `.appex` 迁移未测试。
- **签名与公证**：已安装的 2.0.23 应用通过 `codesign --verify --deep --strict` 与 `spctl`，来源为 Notarized Developer ID；`mate`、`tm_query`、`CommitWindowTool`、`PrivilegedTool`、`Dialog.tmplugin`、`Dialog2.tmplugin`、`TextMateQL.qlgenerator` 也都单独带有 hardened runtime 签名。`bin/rave` 会为每个可执行目标单独签名，默认 `CS_FLAGS` 已包含 `--options runtime`。
- **仍未验证**：因为缺少 7 个子模块与 Homebrew 依赖，没有执行完整构建，实际编译错误与第三方库（boost、capnp、google-sparsehash、multimarkdown、ninja、ragel）在新工具链上的兼容性未知；没有启动已安装应用做界面或 HTML 输出回归；特权辅助工具与公证上传未做端到端测试；没有性能采样。

## P0：构建与分发（修复前现状；已于 2026-12-16 实施，见文末「P0 实施记录」）

| 项 | 位置 | 复核结论 | 建议 |
| --- | --- | --- | --- |
| 本机准备 | `.gitmodules`、README、CI | 当前工作树 7 个子模块为空，Homebrew 依赖未安装，`local.rave` 不存在。README 已写 `git clone --recursive`，CI 已配置 `submodules: recursive`，所以这是本机签出状态，不是仓库遗漏 | 在现有检出中执行 `git submodule update --init --recursive` 并安装依赖；README 可补一句已有检出如何初始化子模块 |
| 依赖定位 | `configure:16-24`、`README.md:56` | `configure` 只检查 `/usr/local/include` 与 `/usr/local/lib`，Apple Silicon 的 Homebrew 在 `/opt/homebrew`，必然失败；README 的 `PATH` 示例也只有 `/usr/local/bin`。SDK 自带 `usr/include/curl/curl.h`，`Frameworks/network` 链接的 curl 不需要额外安装 | 用 `brew --prefix` 或 `$HOMEBREW_PREFIX` 探测前缀并写入 `local.rave`，保留手工覆盖入口；README 补充 `/opt/homebrew/bin` |
| 部署目标 | `default.rave:1` | `APP_MIN_OS` 为 `10.12`，低于 SDK 27.2 下限 `12.0`；实测产物 `minos` 被钳到 `11.0`，与 `Info.plist` 中的 `LSMinimumSystemVersion` 不一致，并触发 libc++ 警告。`Info.plist`、`AC_FLAGS`、`FLAGS`、`LN_FLAGS` 与 `local-orig.rave:4` 的 `IB_FLAGS` 都引用 `${APP_MIN_OS}`，改一处即可全部同步 | 将 `APP_MIN_OS` 改为 `12.0`；不需要分别修改 plist 或资源编译参数 |
| 公证 | `bin/rave:1238-1248`、`local-orig.rave:28`、`bin/notarize_await` | 使用 `xcrun altool --notarize-app` 与自写轮询脚本。Xcode 27.10.4 里仍能看到 `altool` 可执行文件，但 Apple 已停止接受 `altool` 的公证提交 | 改用 `xcrun notarytool submit --wait` 与 `stapler staple`，凭据使用 keychain profile，去掉明文 `user`/`pass` 参数并删除 `notarize_await` |
| 发布配置 | `local-orig.rave:3-5,13-24,26-44` | 引用 `~/.nix-profile` 路径，release 同时构建 `arm64` 与 `x86_64`；发布宏还依赖 `hub`、`pbzip2`、`pass`、签名私钥等本机没有的工具，不是通用配置 | 按仅 arm64 的范围删除 x86_64 块与 nix 路径，改为读取依赖前缀；把发布步骤依赖的工具和密钥要求写入文档或独立发布脚本 |
| 签名身份 | `default.rave:2`、`default.rave:23` | 默认 `CS_IDENTITY` 为 `-`（ad-hoc），只能本机运行；hardened runtime 已经由 `CS_FLAGS` 启用，release 也带 `--timestamp`，嵌套可执行文件由 `bin/rave` 分别签名，已安装应用验证通过。缺的是发布身份而非签名选项 | 无需改签名逻辑；在文档中区分开发构建与 Developer ID 发布构建，发布构建检查 `APPLE_DEVELOPER_ID` 已设置 |
| CI 与旧文件 | `.github/workflows/build.yml`、`.travis.yml` | 使用 `actions/checkout@v2`；子模块已递归检出，brew 依赖清单与 `configure` 检查项一致，但 `configure` 在 Apple Silicon 上会因 `/usr/local` 失败；没有测试步骤。`.travis.yml` 是 Xcode 7.2 时代的死文件 | 升级 checkout 版本，修复 `configure` 后让 CI 跑 `configure`、`ninja TextMate` 与各框架测试；删除 `.travis.yml` |
| 脚本解释器 | `bin/` 下 7 个脚本、`bin/rave:1565` | `expand_variables`、`extract_changes`、`gen_build`、`gen_credits.rb`、`gen_html`、`gen_test`、`update_changes` 的 shebang 写死系统 Ruby 框架路径；系统 Ruby 2.6.10 在本机仍存在且能运行。`bin/rave` 用 `#!/usr/bin/env ruby`，第 1565 行调用 `File.exists?`，新版 Ruby 已移除该方法，如果 PATH 里先找到 Ruby 3.2 及以上版本，生成构建文件会失败 | 统一解释器策略：要么显式固定可用的 Ruby，要么修复 `File.exists?` 并在新 Ruby 下跑通全部脚本；长期再评估迁到 Python 3 |

## P1：运行时与 API 适配（复核时现状；主体已于 2026-12-16 实施，见文末「P1 实施记录」）

| 等级 | 项 | 位置 | 复核结论与建议 |
| --- | --- | --- | --- |
| 中高（长期风险，工作量最大） | WebKit1 `WebView` | `Frameworks/HTMLOutput/src/` 下 `OakHTMLOutputView.mm`、`browser/HOBrowserView.mm`、`HOWebViewDelegateHelper.mm`、`helpers/HOJSBridge.mm`、`helpers/HOAutoScroll.mm`、`helpers/WebView Additions.mm` | API 自 10.14 起弃用，但 macOS 27.3 运行时里 `WebView`/`WebFrame`/`WebScriptObject` 仍在，未观察到移除。迁移到 `WKWebView` 不是纯接口替换：`windowScriptObject` 注入要改为 `WKUserContentController` 与 `WKScriptMessageHandler`，而 `WKScriptMessageHandler` 是单向异步消息，无法直接复刻 `TextMate.system()` 同步调用返回 stdout 与退出码的语义；`about` 窗口的 `WKWebView` 只覆盖只读页面，不能证明 JS 桥接可平移。建议先确认依赖同步 `TextMate.system()` 的 bundle 范围，再决定异步化方案；在当前系统上不要优先动它 |
| 中（长期风险） | QuickLook 生成器 | `Applications/QuickLookGenerator/`、`Applications/TextMate/default.rave:32` | SDK 27.2 中 `QuickLook.framework/Headers/QLGenerator.h` 的生成器回调标注为自 macOS 12.0 起弃用（`macos(10.0, 12.0)`）；初版写的「macOS 15.0 起废弃」对应的是 `QLThumbnail.h`/`QLThumbnailImage.h` 里另一组取缩略图的 API。实机上 2021 版 `.qlgenerator` 仍能生成缩略图，不是当前故障。迁移 `.appex` 除打包与沙盒 entitlements 外，还要先解决数据访问：`generate.mm` 的 `initialize()` 直接读取 `~/Library/Caches/com.macromates.TextMate/BundlesIndex.binary`、`~/Library/Application Support/TextMate/Global.tmProperties` 和用户 bundle，用 `initWithSuiteName:@"com.macromates.TextMate"` 读主题，并对 `.scpt` 使用 `OSAScript`；这些在沙盒扩展里不能照搬，需要预置默认 bundle 与索引、或使用 app group。建议先出沙盒方案再实施 |
| 中高（功能依赖，待实测） | 特权辅助工具与旧授权 API | `Shared/include/oak/compat.h:20`、`Frameworks/authorization/src/server.cc:26`、`Frameworks/Preferences/src/TerminalPreferences.mm:50`、`Applications/PrivilegedTool/src/install.cc:61-110` | `AuthorizationExecuteWithPrivileges` 自 10.7 起弃用，用于读取或写入 root 权限文件（`Frameworks/file/src/open.cc:181`、`save.cc:145`）以及在终端偏好里安装 `mate`；安装的 launchd plist 仍使用 `OnDemand`、`ServiceIPC`、`Sockets.MasterSocket` 等旧键，并用 `launchctl load`/`unload`。符号在 macOS 27.3 仍存在，但需要管理员授权，尚未做端到端测试。建议先在最新系统上实测这两个功能；若失效，迁移到 `SMAppService` 与受签名的 launchd helper，并重写 plist |
| 中 | 旧通知接口与日志格式 | `Frameworks/CrashReporter/src/CrashReporter.mm:24,38-79,140-175` | 同时保留 `NSUserNotification`（10.14 起弃用）与 `UNUserNotificationCenter` 两套实现；最低版本提到 12.0 后可删除旧分支。`NSUserNotification` 类在 macOS 27.3 仍存在。同文件第 174、266、271、276 行的 `os_log` 格式串把 `public` 误写成 `publuc`（初版漏了第 276 行），会导致日志脱敏或格式异常，属实际缺陷，应一并修复 |
| 中低 | AddressBook | `Frameworks/BundleEditor/src/BundleEditor.mm:372` | 用 `ABAddressBook sharedAddressBook` 取默认邮箱；框架在 macOS 27.3 仍可加载，但接口早已弃用。改用 Contacts 的 `CNContactStore` 时注意需要异步请求权限并用 `unifiedMeContactWithKeysToFetch` 取本人联系人；`Info.plist` 已有 `NSContactsUsageDescription` |
| 低 | 兼容层与全局 PCH | `Shared/include/oak/sdk-compat.h`、`Shared/PCH/prelude.m`、`prelude-mac.h`、`prelude.c` | `sdk-compat.h` 的三段 `#if` 都以 SDK 版本为条件；SDK 27.2 已定义 `MAC_OS_X_VERSION_10_16` 且最大值高于 11.0，因此这些补声明当前根本不参与编译，删除属于清理而非兼容修复。全仓有 30 处 `@available(macos 10.13 至 11.0)` 分支，最低目标设为 12.0 后恒为真，可逐步简化。PCH 合计引入 66 个不重复系统头（`prelude.c` 47、`prelude-mac.h` 12、`prelude.m` 7），含 WebKit、Carbon、AddressBook、ExceptionHandling、curl 等；拆出显式导入可缩短编译时间并暴露隐藏依赖，但要做全量编译验证 |
| 低 | 异常处理 | `Frameworks/OakDebug/src/OakAssert.mm:114-115` | `NSExceptionHandler` 与 ExceptionHandling 框架已弃用，框架在 macOS 27.3 仍存在。可换成 `NSSetUncaughtExceptionHandler` 或只保留信号处理，但会改变异常日志行为，属于可选清理 |
| 低 | 状态恢复 | `Applications/TextMate/src/AppController Documents.mm`、`AppController.mm` | 未实现 `applicationSupportsSecureRestorableState:`，较新 macOS 下 AppKit 会记录警告。补上并返回 `YES` 即可，但会话恢复是自研实现，需要回归验证 |
| 低 | 网络安全配置 | `Applications/TextMate/Info.plist:35-39` | `NSAllowsArbitraryLoads` 为 `true`，放开全部明文 HTTP。它不是系统兼容故障；迁移到 `WKWebView` 或收紧配置前，先确认 bundle 的远程输出与本地 HTML 不受影响 |
| 低 | 沙盒与 entitlements | `Applications/TextMate/Entitlements.plist`、`Applications/TextMate/src/TMPlugInController.mm:55-95,123-136` | `com.apple.security.cs.disable-library-validation` 的实际原因是 `TMPlugInController` 用 `loadAndReturnError:` 在进程内加载 `.tmplugin`，来源包括应用自带 `Contents/PlugIns` 与 `~/Library/Application Support/TextMate/PlugIns`；内置的 `Dialog.tmplugin` 也是被加载的插件，不是单独可执行文件。若保留第三方插件支持就应保留该 entitlement；否则需先评估移除插件机制。release 已把 `get-task-allow` 设为 `false`；另外两项 sandbox entitlement 在非沙盒应用里无实际作用。Quick Look 扩展需要单独的最小沙盒权限与数据共享方案 |
| 低 | 界面外观 | `Frameworks/OakTextView/src/OakTextView.mm:829`、`Frameworks/OakAppKit/src/OakToolTip.mm:60-61`、`Frameworks/OakAppKit/src/OakKeyEquivalentView.mm:210`、`Applications/QuickLookGenerator/src/generate.mm:212-216`、`Frameworks/Preferences/src/Preferences.mm:122` | 深浅色判断已在用 `bestMatchFromAppearancesWithNames:`；`NSWindowToolbarStylePreference` 只在偏好设置窗口使用（初版把外观代码误引到 `DocumentWindowController.mm:199`，该行实际是创建文档窗口）。先用 SDK 27 构建后目测工具栏、标题栏、标签栏和弹窗，有问题再逐项调整，不做预设性重写 |

## P2：性能、安全与工程化（先测量，后优化）

尚未编译和采样，以下是观察点，不是结论。

- **构建速度**：PCH 引入 66 个系统头，且包含 WebKit、Carbon 等重头文件；清理后预计能缩短全量编译。release 目前使用 `-Os -flto=thin`，热点库（`Frameworks/layout`、`buffer`、`regexp`、`scope`）可评估单独使用 `-O2`；`ccache` 一类编译器缓存的收益未验证。部署目标改为 12.0 后，每个翻译单元的 libc++ 警告也会消失。
- **编辑延迟与渲染**：关注 `Frameworks/layout` 的增量排版与软换行计算、`Frameworks/OakTextView` 的绘制路径。用 `xctrace` 录制大文件（数千行、长行、带语法高亮）下的输入延迟，再做针对性优化。没有 profile 数据前不建议改动核心数据结构。
- **线程阻塞点**：`Frameworks/document/src/OakDocument.mm:1320` 在非主线程调用时 `dispatch_sync` 到主队列；`Frameworks/OakCommand/src/OakCommand.mm:713,721` 在后台读取管道时同步回主队列投递数据；`Frameworks/HTMLOutput/src/helpers/HOJSBridge.mm:179-189,236` 在存在回调时同样同步到主队列（无回调时走全局队列）；`Frameworks/scm/src/scm.cc:336,368` 的查找走单一串行缓存队列，SCM 刷新密集时可能排队。用 Time Profiler 确认是否落在实际卡顿路径上。
- **启动时间**：启动阶段加载 bundle 索引（Cap'n Proto 加 kvdb）与扫描插件目录，可用 `os_signpost` 打点各阶段；`Applications/QuickLookGenerator/src/generate.mm` 也在请求线程里读取缓冲与索引，迁移扩展时可一并优化。
- **文件浏览与图标**：近期提交把图标统一到 `TMFileReference`，适合检查 `NSWorkspace` 图标查找的缓存命中率，尤其是网络卷与大量文件目录。
- **更新签名算法**：`local-orig.rave:43` 用 `openssl dgst -dss1` 签名更新包，`Info.plist` 的 `TMSigningKeys` 是 DSA 公钥，`Frameworks/SoftwareUpdate/src/OakDownloadManager.mm:436-458` 用 `SecVerifyTransformCreate` 验签。DSA 与 SHA-1 已属弱算法；若继续提供自动更新，建议迁到 ECDSA P-256 或 Ed25519 配 SHA-256。macOS 27.3 是否仍接受 DSA 验签未测试，当前也没有可用的已签名更新包来验证。
- **测试与回归**：各框架已有 CxxTest 测试源码（`bin/CxxTest` 子模块已就位），但当前 `bin/rave` 没有生成 `.tm_properties` 里引用的 `<framework>/test` 目标，生成后的 `build.ninja` 中没有测试目标，CI 暂无法直接跑测试；需要先补测试目标生成规则。接入测试是后续任何重构的安全网。

## 未验证事项

- 未实际编译，编译错误与警告清单未知；已做的只是单条 flag、PCH 语法、XIB 编译和最小 LTO 链接验证。Homebrew 中 boost、capnp、google-sparsehash、multimarkdown、ninja、ragel 的当前版本是否兼容 clang 21 尚未验证。
- 没有启动已安装的 TextMate 2.0.23 做功能回归；WebKit1、特权辅助工具、通知、AddressBook 只验证了类或符号存在，没有验证实际读写与界面行为。
- QuickLook 只验证了缩略图生成，没有验证预览面板；把生成器改成 `.appex` 后的沙盒行为没有验证。
- 没有性能采样；DSA 验签在最新系统上的行为未测试。

## 建议实施顺序

1. 初始化子模块、安装 Homebrew 依赖，修改 `configure` 的路径探测与 `APP_MIN_OS` 为 12.0，执行 `./configure && ninja TextMate`，收集真实编译错误后再修代码。
2. 跑各框架 CxxTest 测试，并对已安装应用能正常工作的关键路径做冒烟测试：打开大文件与长行、`show_as_html` 输出窗口及其 `TextMate.system()` 调用、Bundle 编辑器、崩溃报告、文件浏览器图标、编辑 root 权限文件、终端偏好安装 `mate`、系统 Quick Look 预览源码文件。
3. 整理发布链：仅 arm64 的 `local-orig.rave`、Developer ID 签名、`notarytool` 公证与 `stapler` 装订；用 `otool -l` 确认 `minos` 为 12.0，用 `codesign -dv`、`codesign --verify --deep --strict`、`spctl -a -vv`、`xcrun stapler validate` 检查产物。
4. 完成上述基线后，再按成本与风险决定 P1 项：先做确定性高的小项（通知旧分支与 `publuc`、Contacts、状态恢复、PCH 清理），再评估特权辅助工具，最后才处理 QuickLook 扩展与 WebKit1 迁移。
5. 用 `xctrace record --template 'Time Profiler'` 记录编辑大文件与启动过程的基线，再决定 P2 的性能改动。

## P0 实施记录（2026-12-16）

本次已按 P0 修改并完成实际构建，改动尚未提交：

- `configure` 现在依次读取 `DEPENDENCY_PREFIX`、`HOMEBREW_PREFIX` 与 `brew --prefix`，再回退探测 `/opt/homebrew`、`/usr/local`、`/opt/local`；依赖头通过 `-isystem` 引入，避免 `/opt/homebrew/include/plist/plist.h` 遮蔽项目的 `<plist/plist.h>`；发现静态库 `libcapnp.a` 与 `libkj.a` 时写入 `local.rave` 使用静态链接，否则退回 `-lcapnp -lkj`。
- `default.rave` 的 `APP_MIN_OS` 改为 `12.0`，并新增 `CAPNP_LIB`、`KJ_LIB` 变量；`Frameworks/plist/default.rave` 与 `Frameworks/encoding/default.rave` 改用这两个变量。`bin/rave` 的链接命令调整为 `clang -o $out $in $flags`，让静态库排在目标文件之后。
- `bin/rave` 的公证改为 `xcrun notarytool submit --keychain-profile … --wait`，删除 `bin/notarize_await` 与 `altool` 轮询；`local-orig.rave` 删除 nix 路径和 x86_64 架构块，使用 `APPLE_NOTARY_PROFILE`；`File.exists?` 改为 `File.exist?`，并设置 `Encoding.default_external = Encoding::UTF_8`。
- 7 个 Ruby 构建脚本的 shebang 改为 `/usr/bin/env ruby`，同样设置 UTF-8 默认外部编码。此前在缺少 locale 的环境里，`bin/rave` 写 `outputs.json`、`bin/gen_html` 处理含 Unicode 的文档都会因 US-ASCII 编码报错，这也是本次实际构建中暴露的阻塞项。
- CI 的 `actions/checkout` 升到 v4，删除 `.travis.yml`；README 补充已有检出的子模块初始化命令与 `/opt/homebrew/bin` 路径示例。
- 验证结果：初始化 7 个子模块并安装 Homebrew 依赖后，`./configure && ninja TextMate` 成功完成；产物 `/Users/sunbowei/build/textmate/release/Applications/TextMate/TextMate.app` 的主程序、`mate` 与 QuickLook 生成器均为 arm64，`minos` 与 `LSMinimumSystemVersion` 均为 12.0，应用内已无 `/opt/homebrew` 动态库依赖，`codesign --verify --deep --strict` 通过，签名是带 hardened runtime 的 ad-hoc 签名。
- 遗留限制：本机 Homebrew 的 capnp 与 kj 静态库对象本身按 macOS 27.0 构建，链接器会警告对象版本高于目标 12.0；若要分发到 macOS 12 至 26，需要用最低目标 12.0 重新构建这些依赖。公证流程未实际提交（缺少 `APPLE_NOTARY_PROFILE` 凭据），也未启动新构建的应用做界面回归。

## P1 实施记录（2026-12-16）

本次已实施 P1 的大部分条目，改动尚未提交：

- **WebKit1 迁移到 `WKWebView`**：`Frameworks/HTMLOutput` 的 `HOBrowserView`、`HOWebViewDelegateHelper`、`OakHTMLOutputView` 与 `HOJSBridge` 全部改用 `WKWebView`。为保留 `file://` 样式表与脚本访问，命令输出通过本地文件源的外壳页加 iframe `document.write` 流式写入；为保留同步 `TextMate.system()`，同步调用经 `WKUIDelegate` 的 `prompt` 桥执行，异步调用改为 `WKScriptMessageHandler` 消息。`HOAutoScroll` 由注入脚本替代，`WebView Additions.mm` 改为 `WKWebView Additions.mm`，`OakCommand` 中自定义 `NSURLProtocol` 删除。`PlugIns/dialog` 子模块中的 `TMDHTMLTips.mm` 也迁移到 `WKWebView`；整个仓库已无 WebKit1 的 `WebView`、`WebFrame`、`WebScriptObject` 等符号引用。
- **QuickLook 生成器迁移为扩展**：删除旧 `.qlgenerator` 目标，新增 `TextMateQLPreview.appex` 与 `TextMateQLThumbnail.appex`，分别实现 `QLPreviewProvider` 的 RTF 数据预览与 `QLThumbnailProvider` 缩略图；两者带沙盒与只读用户文件 entitlements。共享模块首次运行时从宿主应用 `Resources/DefaultBundles.tbz` 解压默认 bundle 到扩展容器缓存并建立索引；主题优先读 `com.macromates.TextMate` 偏好，缺失时回退内置主题。
- **小项**：`CrashReporter` 删除 `NSUserNotification` 与可用性分支，修正 4 处 `publuc` 日志格式串；`BundleEditor` 改用 Contacts 的 `CNContactStore` 并异步请求权限；`OakAssert` 改用 `NSSetUncaughtExceptionHandler`；实现 `applicationSupportsSecureRestorableState:`；ATS 从 `NSAllowsArbitraryLoads` 收敛为 `NSAllowsArbitraryLoadsInWebContent` 与 `NSAllowsLocalNetworking`；移除两项未使用的沙盒 entitlement，保留 `disable-library-validation` 以支持第三方 `.tmplugin`。
- **兼容层与 PCH**：删除 `sdk-compat.h`，移除全部 30 处已恒真的 `@available` 分支及其旧回退代码；PCH 不再全局导入 AddressBook、ExceptionHandling、WebKit、Quartz、Carbon、AudioToolbox、ServiceManagement、OSAtomic 与 machine/byte_order，需要这些框架的源文件改为显式导入。新增 `Shared/include/oak/webkit.h` 按需导入 WebKit 子头，避免 umbrella 头中的 `<Network/Network.h>` 与项目 `<network/network.h>` 在大小写不敏感文件系统上冲突。`oak::os_major/os_minor/os_patch` 改用 `kern.osproductversion` 替换 `Gestalt`。
- **特权辅助工具**：`Applications/PrivilegedTool/src/install.cc` 按 `launchd.plist(5)` 移除无效的 `OnDemand`、`ServiceIPC` 键，并把 `launchctl load/unload` 改为 `launchctl bootstrap system` 与 `launchctl bootout system/<label>`。`AuthorizationExecuteWithPrivileges` 仍保留在 `oak/compat.h`：完整迁移到 `SMAppService`/`SMJobBless` 需要 Developer ID 签名与管理员交互测试，当前 ad-hoc 构建无法验证，未强行改造。
- **验证结果**：`ninja TextMate` 通过；主程序与两个 `.appex` 均为 arm64、`minos` 12.0，主程序 `LSMinimumSystemVersion` 为 12.0，`codesign --verify --deep --strict` 通过，两个 `.appex` 单独签名验证通过并带沙盒 entitlements。测试时已用 `pluginkit` 注册两个扩展，`qlmanage -t` 能生成缩略图；但无法确认请求由新缩略图扩展处理（扩展沙盒缓存为空，可能命中了已安装旧版 `.qlgenerator` 或 Quick Look 缓存），预览扩展未做界面验证。未启动新构建应用做功能回归。
- **遗留**：`PlugIns/dialog` 子模块内有 2 个文件被修改（`TMDHTMLTips.mm`、`TMDIncrementalPopUpMenu.mm`），提交父仓库前需要单独提交子模块并更新指针；`AuthorizationExecuteWithPrivileges` 与相关管理员交互功能未端到端测试；HTML 输出、JS 桥接与 QuickLook 扩展未做界面级验证。
