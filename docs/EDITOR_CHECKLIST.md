# Drift 代码编辑器功能 Checklist 与缺口审计

> 审计日期：2026-12-20  
> 审计对象：Drift（`src/`）  
> 审计方式：静态代码阅读 + 现有测试清单核对；P0 bug 已随后修复并补回归测试 `tests/test_editor_bugs.nim`  
> 图例：✅ 已实现可用 ｜ 🟡 部分实现 / 有明确缺陷 ｜ ❌ 缺失或未接入

## 0. 先区分两类 Checklist

| 类型 | 用途 |
|---|---|
| **Code Editor Feature Checklist** | 列出代码编辑器应支持哪些功能，适合从零开发编辑器时逐项验收 |
| **Editor Test / Acceptance Checklist** | 列出每项功能的具体行为、边界条件和测试标准，真正容易遗漏的是编辑行为、键盘交互、选区与撤销语义 |

本文第 3 节是第一种，第 5 节是第二种。对 Drift 来说，单纯看“有没有语法高亮”意义不大，真正需要防回归的是：

1. **Text Buffer**：高效、无损的文本存储与修改
2. **Cursor / Selection Model**：光标、选区、多光标状态
3. **Undo / Redo Engine**：可组合、可撤销的编辑操作
4. **Text Layout Engine**：shaping、行布局、换行、双向文本、折叠与滚动

## 1. 推荐分层

| 等级 | 范围 | Drift 现状 |
|---|---|---|
| **L1** | 基础文本编辑器，能够可靠地编辑代码 | 已修复数据保真 / 脏状态 / 撤销历史 / 选区边界等 P0 bug；IME 组合输入仍待真机完善 |
| **L2** | 类似 Sublime Text 的轻量代码编辑器 | 已有搜索替换、命令面板、主题、分屏、Sticky Scroll；缺折叠、空白符渲染、多光标、只读模式等 |
| **L3** | 类似 VS Code：LSP、Diagnostics、Completion、Refactoring | 已有 LSP hover / definition / diagnostics / rename / formatting 等部分能力，不是本次基础清单重点 |

## 2. GitHub 参考项目

| Repo | 值得参考的内容 | 推荐程度 |
|---|---|---|
| `kullna/editor` | 光标、行号、缩进、括号补全、Undo/Redo、RTL | 很推荐 |
| `reqable/re-editor` | 搜索替换、快捷键、缩进、代码补全、折叠 | 很推荐 |
| `akvelon/flutter-code-editor` | 语法高亮、代码折叠、自动补全、主题 | 推荐 |
| `richly/TESTING.md` | 编辑器测试策略、IME、剪贴板、快捷键、Undo/Redo 测试 | 测试参考 |
| `microsoft/vscode` Design Checklist | 可访问性、键盘导航、快捷键自定义、设计规范 | 推荐 |

## 3. 基础功能 Checklist 与 Drift 现状

统计（修复后）：**52 项中 ✅ 33 项、🟡 9 项、❌ 10 项。**

### 3.1 Text Editing Core

| 功能 | 状态 | Drift 现状与证据 | 缺口 / 备注 |
|---|---|---|---|
| Insert / Delete text | ✅ | `SynEdit.handleInput` 处理 `TextInputEvent`；`insertText` / `deleteKey` | 自动闭合与选中选区语义已修复 |
| Backspace / Delete | ✅ | `backspace(smartIndent = s.smartIndent)`、`deleteKey`、`deleteWordLeft/Right` | 智能缩进开关已接入配置 |
| Cursor movement（字符、单词、行） | ✅ | `left/right(ctrl)`、`up/down`、`gotoPos`；`handleInput` 中 `Ctrl`/`Option(Alt)` 均触发按词移动与按词删除（`Option+←/→`、`Option+Shift+←/→`、`Option+Backspace/Delete`） | 上下移动按逻辑行而非软换行后的视觉行 |
| Home / End | ✅ | 智能 Home（首个非空白 ↔ 行首）；End 到行尾；`Ctrl+Home/End` 跳文档首尾 | — |
| Page Up / Page Down | ✅ | `pageUp` / `pageDown`；`Shift+PageUp/PageDown` 保持并扩展选区 | 只按 `span - 2` 行滚动 |
| Text selection | ✅ | 方向键+Shift、Shift+Home/End、`Shift+PageUp/PageDown`、`Ctrl+Shift+Home/End`、鼠标拖选、双击选词、三击选行、Shift+点击 | 有回归测试 |
| Select All | ✅ | 注册为 `edit.selectAll` 命令并绑定 `Ctrl+A`（`app_commands.nim`），命令面板可检索；编辑器右键菜单也有 Select All；`SynEdit.handleInput` 内仍保留 `Ctrl+A` 兜底 | — |
| Mouse drag selection | ✅ | `mouseDragging` / `dragStartPos`；指针捕获由 `app_interaction` 管理 | 有交互测试 `test_app_interaction` |
| Multi-line editing | ✅ | 缓冲区按行存储，插入/删除/选择均可跨行 | — |
| Undo / Redo | ✅ | `Action` + `version` 分组；按词粒度合并连续输入；`indent/dedent/comment` 共享 version | 自动闭合的成对退格改为 `deletePair`，不再清空撤销栈/脏状态（回归测试覆盖） |
| Clipboard Cut / Copy / Paste | ✅ | `edit.copy/cut/paste` 命令 + 剪贴板历史环；粘贴规范化 EOL 并保留 Tab | 应用层命令拦截了 `Ctrl+X`，无选区时实际无操作，到不了 `SynEdit` 的“切整行”分支 |
| IME composition（中文、日文） | 🟡 | 应用以 `WantTextInput` 等待事件；uirelays cocoa 后端实现了 `NSTextInputClient`，commit 文本通过 `TextInputEvent` 送达 | `setMarkedText` 只记录 bool，不显示预编辑文本；`firstRectForCharacterRange` 返回 `(0,0,0,0)` 候选窗定位错误；`selectedRange` 恒为 `(0,0)`。未见 IME 自动化测试，需要 macOS/Windows/Linux 手工验收 |

### 3.2 Code Editing

| 功能 | 状态 | Drift 现状与证据 | 缺口 / 备注 |
|---|---|---|---|
| Syntax Highlighting | ✅ | `synedit.nim` 内置增量高亮器：Nim、C/C++、JS/TS、Python、Rust、Java、C#、XML/HTML、Markdown、Bash、JSON、Console；有 `test_syntax_highlighting` | 无 Tree-sitter/语义高亮（L3 范畴） |
| Line Numbers | ✅ | `showLineNumbers`；命令面板 `editor.toggleLineNumbers` 可切换并持久化 | — |
| Current Line Highlighting | ✅ | `renderPass` 中 `showCursor and thisLine == currentLine` 用 `theme.activeLineBg` | 仅聚焦的活跃视图显示 |
| Auto Indentation | ✅ | `SynEdit.smartIndent` 接入 `config.autoIndent`；`insertEnter` 复制缩进并在 `additionalIndentChars` 后多缩进一级；`backspace` 支持 smart dedent | 闭合括号行回车不会自动回退缩进（仍可手动 Shift+Tab） |
| Tab / Shift + Tab | ✅ | `indent` / `dedent`，支持多行选区缩进和字面 Tab 缩进 | 只插入空格；加载/粘贴时字面 Tab 已保留，无 `useSpaces` 选项 |
| Auto Closing Brackets | ✅ | `editor/auto_close.nim` + `app_editor.handleEditorInput`：插入成对符号、跳过关闭符、成对退格；有选区时走 `SynEdit.insertChar` 包裹选区 | 不区分字符串/注释上下文；成对退格已改为可撤销操作且保持脏状态 |
| Auto Closing Quotes | ✅ | 同上，支持 `"`、`'`、`` ` `` | 同上 |
| Bracket Matching | ✅ | `SynEdit.cursorMoved` 计算 `bracketA/B` 并画 `bracketBg`；`app_lang.updateBracketMatchMarkers` 加 accent marker | 关闭 `bracketHighlight` 时 marker 会一并清除 |
| Toggle Line Comment | 🟡 | `SynEdit.toggleComment`，支持 `#` 与 `//` | 只处理当前行，不处理多行选区；XML/HTML/Markdown 仍用 `# `，不正确；不能按选区混合状态正确取消注释 |
| Code Folding | ❌ | 无折叠模型；`sticky_scroll.nim` 只是滚动时悬浮父作用域标题，不是折叠 | 缺 fold range、gutter 折叠按钮、折叠状态持久化、跨折叠移动/搜索展开 |
| Word Wrap | 🟡 | `drawRun` / `smartWrap` 自动软换行，行号 gutter 宽度自适应，`test_synedit_wrap` 覆盖绘制 | 是**强制开启**的软换行，没有 `wordWrap` 配置开关（`config` 中无该字段，旧 `EditorState.wordWrap` 未接入）；关闭时也没有横向滚动；上下移动不按视觉行 |
| Whitespace Rendering | ❌ | 无空格/制表符/行尾可视化；字面 Tab 现在会保留并在渲染时展开为列宽 | 缺显示空格点、Tab 箭头、行尾符 |
| Minimap（可选） | ❌ | 无代码缩略图；`drawScrollMarks` 只画 diff/诊断标记 | 可选功能，优先级低于 L1/L2 核心 |

### 3.3 Navigation & Search

| 功能 | 状态 | Drift 现状与证据 | 缺口 / 备注 |
|---|---|---|---|
| Find | ✅ | `search_panel.nim` 行内查找 + 侧栏查找；有 `test_search_panel` / `test_buffer_search` | 查找热点未处理重叠/零宽正则等边界，见第 5 节 |
| Replace | ✅ | 当前匹配替换 + 全部替换；`replaceRange` 共享 version 以便撤销 | 需补“替换全部一次撤销”的验收测试 |
| Find Next / Previous | ✅ | `F3` / `Shift+F3`；`Ctrl+G` 只绑定 `navigate.gotoLine` | 已移除命令表静默覆盖冲突 |
| Search Highlighting | ✅ | `updateMarkers` 给所有匹配加 marker，当前匹配高亮 | 关闭查找时清 marker |
| Go to Line | ✅ | `Ctrl+G` 输入框 → `gotoLine`，越界会 clamp | 无列号输入；负数/非数字静默忽略 |
| Go to Matching Bracket | ✅ | `app.gotoMatchingBracket` + `navigate.matchingBracket` 命令，绑定 `Ctrl+Shift+/`，命令面板有入口；`test_editor_bugs.nim` 覆盖嵌套、引号、不匹配不移动 | — |
| Go to Word | ❌ | 无“跳到单词 / 选区匹配词”命令；`Ctrl+Space` 是词索引补全，`workbench.gotoSymbol` 是 LSP 符号 | 需明确产品定义（同词跳转 / 下一个匹配词） |
| Document Outline（进阶） | 🟡 | 命令面板有 LSP `workbench.gotoSymbol` / `gotoSymbolInWorkspace`；Sticky Scroll 显示作用域标题 | 没有常驻 Outline 面板；命令面板已移除与 `folder.open`/`view.toggleTerminal` 冲突的假快捷键显示 |

### 3.4 Display & Interaction

| 功能 | 状态 | Drift 现状与证据 | 缺口 / 备注 |
|---|---|---|---|
| Horizontal / Vertical Scrolling | 🟡 | 垂直滚动：滚轮、滚动条、PageUp/Down、`scrollTo`、`centerLine` | 无横向滚动：`SynEdit` 只有 `firstLine` 没有 `firstColumn/xOffset`，长行永远软换行 |
| Smooth Scrolling | ❌ | `wheelScroll` 每次按 `delta * 3` 行跳转；`preciseLines` 被忽略 | 无像素级平滑滚动、无触摸板惯性/动画 |
| Scroll Beyond Last Line | ❌ | `scrollLines` clamp 到 `numberOfLines - 1`；`centerLine` clamp 到最后一行贴底 | 最后一行不能滚到视口顶部 |
| Customizable Font | ❌ | `app.init` 硬编码 `FiraCode-Regular.ttf` 14px；UI/终端字体也硬编码 | 无字体族/字号配置、无 UI 设置项、无 Ctrl+=/- 缩放 |
| Font Ligatures | 🟡 | 内置 FiraCode（具备连字字形） | 没有连字开关/配置；token 绘制路径是否触发 shaping 取决于 uirelays 后端，未做验证 |
| Light / Dark Theme | ✅ | 主题选择器 + `resources/themes/*.yml/json`（含 light）| — |
| HiDPI Support | 🟡 | uirelays 提供 `scaleX/scaleY/uiScale`；cocoa 后端按 backing scale 渲染；Drift 只把 `layout.scaleX` 传给 `setIconScale` | 字体和布局尺寸不随 `uiScale` 缩放；无跨平台 HiDPI 测试 |
| Multiple Selection | ❌ | 无多光标；`core/selection.nim` 的 `MultiSelection` 未接入；分屏只是同一缓冲区多个独立视图 | 缺 add cursor above/below、点击加光标、全选同词、重叠合并、多光标编辑/撤销同步 |
| Read-only Mode | ❌ | `SynEdit.readOnly: int` 只保护前缀位置（终端输出/标签列表），`Buffer.readOnly` 仅 diff 视图设置；无用户可见切换 | 编辑命令（deleteLine / toggleComment 等）也不检查只读标记；需统一只读模式 |
| Context Menu | ✅ | 编辑器右键菜单由 `ui/context_menu.nim` 的 `populateEditorContextMenu` / `buildEditorContextMenu` 构建：Undo / Redo / Cut / Copy / Paste / Select All / Toggle Line Comment / Find Selection / Go to Definition，均按选区、剪贴板、撤销栈、只读与 LSP 状态置灰，点击走 `app.commands.exec` 与快捷键同一命令；Diff/图片缓冲保留精简剪贴板菜单；`test_editor_bugs.nim` 覆盖菜单项与禁用态 | — |
| Keyboard Shortcut Customization | 🟡 | `keybindings.toml` + 文件 mtime 热重载，可覆盖 `app.commands` 已注册 id；`Ctrl+Shift+F`(工作区搜索)、`Shift+Alt+F`(格式化)、`F2`(重命名)、`Shift+F12`(引用) 已真正绑定；有默认注释模板 | 仍无冲突检测 UI；可用键名表有限；部分仅命令面板命令不可覆盖 |

### 3.5 File Handling

| 功能 | 状态 | Drift 现状与证据 | 缺口 / 备注 |
|---|---|---|---|
| Open / Save / Save As | ✅ | 文件对话框、最近文件、Reopen Closed Tab、Save As | — |
| Dirty State Tracking | ✅ | `SynEdit.changed` → 标题/标签 `*`、自动保存、外部修改检测 | 单标签关闭、关闭分屏、退出均走未保存确认（共享同一文档的其它分屏不重复提示） |
| Encoding Detection | ✅ | 状态栏显示 `b.ed.encoding`；`decodeFileText` 识别 UTF-8 BOM、UTF-16 LE/BE BOM；无 BOM 视为 UTF-8 | 无 BOM 的 UTF-16/UTF-32 与非法 UTF-8 仍无检测/回退提示 |
| UTF-8 / UTF-16 | ✅ | 内部 UTF-8；UTF-8 BOM 剥离/保存恢复；UTF-16 LE/BE 与代理对解码/回编码；`isBinaryFile` 放行 UTF-16 BOM | 文件监视重载也经过同样的解码路径 |
| Line Endings（LF / CRLF） | ✅ | `setText` 把 CRLF/CR 规范为内部 LF 并记录首个行尾风格；`saveToFile` 按风格还原；状态栏与点击菜单使用 `ed.eol`；粘贴规范化 EOL | 混合行尾会统一为检测到的首个风格；无混合行尾保留 |
| Large File Handling | 🟡 | Gap buffer + 增量高亮（只高亮可见/变更行）是良好基础；二进制检测只扫前 8KB | 无文件大小上限/大文件模式/流式加载；`updateStatus`、`syncDocumentViews`、`search` 等会调用 `fullText()` 生成全量字符串；缺 10MB+ / 百万行基准测试 |
| File Change Detection | ✅ | `file_watcher.nim` + `handleWatchedFileModified`：未修改自动重载，已修改弹 Reload/Keep；`test_file_reload` / `test_file_watcher` | 需补删除/重命名/快速连续修改的边界测试 |
| Drag & Drop Files | ❌ | uirelays `EventKind` 无文件拖放事件，应用层也无 drop handler | 需要框架层先提供 file drop 事件；不能只靠应用层补 |

## 4. 缺口汇总（按优先级）

### P0：L1 数据正确性 / 会造成用户损失

**已修复（2026-12-20，回归测试见 `tests/test_editor_bugs.nim`）：**

1. ~~自动闭合的成对退格破坏撤销栈和脏状态~~ → `SynEdit.deletePair` 走正常选区删除路径并共享 version；Undo/Redo 与 `changed` 保持正确。
2. ~~单标签关闭不确认未保存修改~~ → `requestCloseBuffer` / `requestCloseBufferIds` 覆盖 `Ctrl+W`、标签关闭、中键、右键 Close、批量关闭、关闭分屏和窗口退出/Quit；同一文档仍有其它分屏视图时不重复提示。
3. ~~文件保真度不足~~ → 字面 Tab 保留；CRLF/CR/LF 规范化与保存还原；UTF-8 BOM、UTF-16 LE/BE（含代理对）解码与回编码；状态栏显示真实编码/EOL；文件监视重载走同一解码路径。
4. **IME 组合输入未达到可用标准** → **仍待处理**（见下）。
5. ~~选区边界行为不完整~~ → `Shift+PageUp/PageDown`、`Ctrl+Home/End`、`Ctrl+Shift+Home/End` 已实现；有选区时输入 opener 会包裹选区。
6. ~~配置/快捷键开关与显示不一致~~ → `autoIndent` 接入所有缓冲区与设置；`bracketHighlight` 关闭时清除 marker；补齐 `Ctrl+Shift+F` / `Shift+Alt+F` / `F2` / `Shift+F12` 绑定；移除 `Ctrl+G` 与 `Ctrl+Shift+G` 的静默覆盖；命令面板不再展示与 `folder.open`/`view.toggleTerminal` 冲突的快捷键。

**仍待处理：**

- **IME 组合输入**：commit 文本能送入编辑器，但没有预编辑文本显示、候选窗位置固定 `(0,0)`、选区/光标查询返回 `(0,0)`；需要真机中文/日文输入验收（主要在 uirelays 平台后端修复）。
- **剪贴板 Cut 无选区行为**：应用层 `edit.cut` 拦截后无选区时不执行 `SynEdit` 的“切整行”回退；需确认产品预期后统一。
- **DialogManager** 已修复隐藏对话框残留（`handleInput` 处理关闭后清理队列）。

### P1：L1 / L2 基本功能缺失

| 缺失项 | 影响 | 建议最小实现 |
|---|---|---|
| Code Folding | L2 代码浏览基本能力 | 基于缩进/括号或 LSP foldingRange 的 fold ranges；gutter 折叠标记；仅渲染可见行 |
| Whitespace Rendering | 代码对齐与排查不可见字符 | `showWhitespace` 配置；空格/制表符/行尾绘制；不污染复制与保存 |
| Multiple Selection | 批量编辑效率 | 多光标模型（光标列表 + 主光标）、`Ctrl+Alt+Up/Down`、`Ctrl+D` 加选同词、统一撤销组 |
| Read-only Mode | 防误编辑 / 查看生成文件 | 命令切换 + 状态栏指示；所有编辑入口统一守卫（输入、粘贴、行操作、自动闭合、命令） |
| Toggle Comment 完整语义 | 多行注释是高频操作 | 多行选区、按语言前缀、混合注释统一加/去、单个撤销组 |
| Word Wrap 开关 + 横向滚动 | 长行代码/日志查看 | 配置 `wordWrap`（默认策略明确）；关闭后 `firstColumn/xOffset` 水平滚动；开启时上下移动按视觉行 |
| 字体设置 / 字号缩放 | 可读性与可访问性 | 配置字体族/字号 + `Ctrl+= / Ctrl+- / Ctrl+0`；重建编辑器字体并刷新布局 |
| 命令/快捷键统一注册 | 避免“显示了但按不出来” | 所有命令统一注册到 `commands`；快捷键从注册表生成；冲突检测 |

### P2：体验与进阶

| 缺失项 | 说明 |
|---|---|
| 平滑滚动 / Scroll Beyond Last Line | 整行跳转改为像素/行平滑；允许最后一行上滚；支持 `preciseLines` |
| Document Outline 面板 | 现有 LSP `documentSymbols` 可复用，做常驻侧栏/树并支持过滤与跳转 |
| Go to Word / 同词导航 | 定义清晰行为后可基于 `word_index.nim` 实现 |
| Minimap（可选） | 可在虚拟化渲染稳定后再做 |
| Drag & Drop Files | 需要 uirelays 增补 drop 事件与平台实现 |
| 大文件策略 | 明确上限、Large File Mode（关高亮/折叠/符号索引）、延迟加载与性能基准 |
| HiDPI 完整适配 | 响应 `WindowMetricsEvent.uiScale`，按 `ScreenLayout.scaled` 缩放 UI/字体，覆盖 Retina 与非 Retina 切换 |
| 字体连字 | 明确渲染后端是否支持 shaping，并提供 `fontLigatures` 开关 |

## 5. Editor Test / Acceptance Checklist（验收补充）

以下标准优先覆盖缺失项与 P0 回归点；测试可在 `tests/test_synedit_*.nim`、`tests/test_interaction.nim`、`tests/test_app_interaction.nim` 以无窗口 stub relay 方式落地，IME / DnD / HiDPI 需真机手测。

### 5.1 文本编辑与选区（TE）

| ID | 行为与边界 | 验收标准 |
|---|---|---|
| TE-01 | ASCII / 中文 / emoji / 组合字符输入、删除、方向键移动、Backspace/Delete | 光标每次移动一个 grapheme；不会拆开 UTF-8 字节序列；删除后内容正确 |
| TE-02 | 选区矩阵：方向键、Shift+Home/End、**Shift+PageUp/PageDown**、Ctrl+Home/End、Shift+点击、双击/三击、拖选 | 所有 Shift 导航保持/扩展选区；拖拽越出视口有自动滚动；反向选择 anchor/caret 语义正确 |
| TE-03 | 撤销分组：连续输入按词分组、选区替换、输入换行、缩进/取消缩进、注释切换、粘贴 | Undo 一步回到操作前状态；新编辑清空 redo；光标落在合理位置；undo 后 `changed` 与保存点一致 |
| TE-04 | 自动闭合：输入 `(` `[` `{` `"` `'` `` ` ``；在 closer 上继续输入；成对 Backspace；**带选区输入 opener**；随后 Undo | 在 closer 上输入只跳过不重复；成对 Backspace 只删一对且**不丢 Undo 栈、不误清 `changed`**；有选区时包裹选区且可一步撤销 |
| TE-05 | 剪贴板：有选区/无选区 Cut、Copy、多行 Paste、含 CRLF/Tab 的粘贴、空剪贴板、剪贴板历史环 | 复制内容与选区字节一致；Cut 一次删除并写入剪贴板；粘贴不丢字符；行为与菜单/快捷键一致 |
| TE-06 | IME：中文拼音/日文假名组合、候选切换、提交、取消、组合中 Backspace/Esc、组合中按快捷键 | 预编辑文本可见且光标位置正确；候选窗跟随光标（非屏幕原点）；提交只插入一次；取消不修改文档；组合期间不触发编辑器快捷键 |

### 5.2 代码编辑（CE）

| ID | 行为与边界 | 验收标准 |
|---|---|---|
| CE-01 | 所有 `editor.*` 开关：autoIndent、autoCloseBrackets、bracketHighlight、showLineNumbers、tabSize | 切换后当前所有缓冲区立即生效并持久化；关闭 autoIndent 后 Enter/Backspace 不再智能缩进；关闭 bracketHighlight 后既无 `bracketBg` 也无 accent marker |
| CE-02 | Toggle Comment：单行、多行选区、混合已/未注释、空行、缩进行、Nim/Python/JS/C/XML/HTML | 每行在缩进后加/去正确前缀；XML/HTML 不用 `#`；一次操作一个 Undo group |
| CE-03 | Bracket Highlight & Jump：光标在括号上/括号前/嵌套/不匹配/字符串中 | 高亮找到正确配对；不匹配时不误配；跳转命令把光标移到配对括号；嵌套计数正确 |
| CE-04 | Code Folding：折叠/展开、嵌套折叠、跨折叠光标移动、搜索命中折叠区自动展开、保存/重开保留或明确重置 | 折叠行隐藏且不参与绘制命中；行号仍正确；撤销/搜索/终端跳转行为符合定义 |
| CE-05 | Whitespace Rendering：显示/隐藏空格、Tab、行尾；切换主题/缩放后仍正确 | 只影响绘制，不影响选择、复制、保存内容；行尾符在软换行处不重复显示 |
| CE-06 | Word Wrap：开/关切换；关闭后水平滚动；开启时上下键按视觉行移动；鼠标点击软换行各段 | 软换行时点击列/行映射正确；关闭换行后长行可水平滚动到任意列且不产生水平滚动残影；滚动条几何正确 |

### 5.3 导航与搜索（NS）

| ID | 行为与边界 | 验收标准 |
|---|---|---|
| NS-01 | Find/Replace：无匹配、空查询、大小写、全词、非法正则、零宽正则、循环查找、Replace All 后 Undo | 非法正则显示错误不崩溃；空查询清空 marker；Replace All 不越界/不死循环；Undo 行为符合定义（建议一次撤销全部） |
| NS-02 | Go to Line：0、负数、超出行数、非数字、末尾行 | 越界 clamp 到合法行；非法输入不崩溃；跳转后光标可见 |
| NS-03 | 导航命令快捷键：Go to Matching Bracket、Outline/Symbol、Workspace Find | 命令面板显示的组合键按下后确实派发对应命令；不存在被后注册静默覆盖的冲突 |

### 5.4 显示与交互（DI）

| ID | 行为与边界 | 验收标准 |
|---|---|---|
| DI-01 | 多光标：上下加光标、点击加光标、选同词、输入/删除/粘贴、复制、Undo、重叠选区、分屏交互 | 所有光标同步编辑且一次 Undo 回到操作前；重叠选区合并；副本通过分屏仍同步 |
| DI-02 | 字体与 HiDPI：改字号/字体、`Ctrl+=/-/0`、Retina ↔ 普通屏切换、连字开关 | 字号变化后行高、gutter 宽度、光标位置、滚动映射全部同步更新；无文字截断/重叠；高分屏不模糊 |
| DI-03 | 只读模式：切换后尝试输入、粘贴、Cut/Delete、自动闭合、行操作、Toggle Comment、Undo/Redo | 所有修改路径被阻止；导航、选择、复制、查找仍可用；状态栏明确显示只读 |
| DI-04 | 编辑器右键菜单：有选区/无选区、空剪贴板、只读、Diff 视图 | 菜单项启用/禁用正确；Cut/Copy/Paste/Select All/Undo/Redo 全部可用且与快捷键走同一命令 |
| DI-05 | 快捷键自定义：覆盖任意可见命令、未知命令 id、非法键名、热重载、冲突 | 所有命令 id 都可绑定并生效；未知/非法项有日志且不影响其他绑定；冲突有明确策略（后者覆盖或提示） |

### 5.5 文件处理（FH）

| ID | 行为与边界 | 验收标准 |
|---|---|---|
| FH-01 | 换行符：打开 LF / CRLF / CR / 混合行尾文件；编辑后保存；切换行尾 | 打开时状态栏显示正确 EOL；未切换时保存保留原 EOL 或按明确配置规范化；混合 EOL 处理有定义；不因加载丢失 `\r` |
| FH-02 | 编码：UTF-8 无 BOM、UTF-8 BOM、UTF-16LE/BE BOM、非法 UTF-8、二进制文件 | 正确识别并显示编码；UTF-16 可读可写并可保存回原编码；BOM 不显示为乱码；非法序列按替换字符/提示处理；二进制拒绝编辑 |
| FH-03 | 文件保真：打开含 Tab 缩进和 CRLF 的文件 → 不做编辑 → 保存 | 除明确配置的规范化外，内容字节不变（Tab 不扩大为空格、EOL 不改变） |
| FH-04 | 未保存关闭：`Ctrl+W`、标签关闭按钮、中键关闭、右键 Close、Close All、窗口退出；有路径/untitled；Save/Discard/Cancel；保存失败 | 所有关闭入口统一弹确认；Cancel 不关闭；untitled 走 Save As；保存失败保留标签并提示；Discard 明确丢弃 |
| FH-05 | 外部修改：磁盘未改动自动重载；本地有修改弹 Reload/Keep；文件被删除/重命名；自身保存不触发重载 | 无重复弹窗、无自触发重载；光标/滚动位置在允许时保留；删除有提示 |
| FH-06 | 大文件：约 10MB / 50 万行文本打开、滚动、输入、撤销、搜索、保存 | 不崩溃；输入/滚动可交互（有可量化延迟预算）；高亮增量执行；搜索可取消；必要时自动进入 Large File Mode |
| FH-07 | 拖放文件/文件夹到窗口（编辑器区、侧栏、未打开文件） | 支持单文件/多文件/文件夹；图片走预览；二进制有提示；替换当前缓冲或新开标签的行为一致；未保存文件遵守关闭确认 |

## 6. 现有测试覆盖对照

| 已覆盖 | 测试文件 |
|---|---|
| 核心选区/双击/多字节/拖拽绘制 | `test_synedit_selection.nim`、`test_synedit_api.nim` |
| 软换行绘制与光标可见性 | `test_synedit_wrap.nim` |
| 多视图同缓冲区 | `test_synedit_views.nim` |
| 搜索/替换、搜索历史、工作区搜索 | `test_search_panel.nim`、`test_buffer_search.nim`、`test_search_engine.nim`、`test_dir_search.nim`、`test_file_search.nim` |
| 文件外部重载 / watcher | `test_file_reload.nim`、`test_file_watcher.nim` |
| 指针捕获 / 交互路由 | `test_interaction.nim`、`test_app_interaction.nim` |
| 语法高亮 / 主题对比度 | `test_syntax_highlighting.nim`、`test_theme_contrast.nim` |
| 分屏 / 标签 / 面板 | `test_split_editor.nim`、`test_tabs.nim`、`test_tab_app.nim`、`test_pane_tree.nim` |
| Bug 回归：自动闭合、选区/导航、autoIndent/括号高亮开关、未保存关闭/退出确认、EOL/Tab/编码保真、快捷键绑定、Option 按词移动、编辑器右键菜单 | `test_editor_bugs.nim` |

**明显缺口**：无 IME 测试、无多光标/折叠/只读/字体缩放测试、无快捷键解析冲突 UI 测试、无大文件基准；EOL/编码回归已由 `test_editor_bugs.nim` 覆盖。

## 7. 建议落地顺序

1. **M0 — L1 止血（已完成，2026-12-20）**
   - ✅ 自动闭合成对退格不再破坏 Undo/脏状态；选区包裹已修复；回归测试 `tests/test_editor_bugs.nim`。
   - ✅ 关闭入口统一未保存确认（`Ctrl+W`、标签 X、中键、右键、批量关闭、关闭分屏、退出）。
   - ✅ 文件 IO 保真：Tab 保留、EOL 保留/切换、UTF-8 BOM / UTF-16 LE/BE 检测与编码显示。
   - ✅ `autoIndent` / `bracketHighlight` 开关实际生效；补齐真实快捷键并清理 `Ctrl+G` 冲突。
2. **M1 — L1/L2 行为补齐**
   - ✅ `Shift+PageUp/PageDown`、`Ctrl+Home/End`、选区包裹自动闭合。
   - ✅ Go to Matching Bracket；编辑器右键菜单补全（含禁用态）；`Ctrl+A` 注册为 `edit.selectAll`；macOS `Option+←/→` 按词移动。
   - Toggle Comment 多行/多语言。
   - IME 真机验收并修预编辑/候选窗定位（主要在 uirelays 平台后端）。
3. **M2 — L2 核心能力**
   - Code Folding、Whitespace Rendering、Read-only Mode、Multiple Selection、Word Wrap 开关+横向滚动、字体/字号缩放。
4. **M3 — 体验与基础设施**
   - Smooth scroll / scroll beyond last line、Outline 面板、大文件模式与基准、HiDPI 全量适配、Drag & Drop（依赖 uirelays）、Minimap（可选）。
