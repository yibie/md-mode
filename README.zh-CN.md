# md-mode

[English](README.md)

`md-mode` 是一个用于在 Emacs 中编写和阅读 Markdown 笔记的主模式，提供实时样式、类 Org
的结构化编辑、同缓冲区渲染视图以及可选的本地笔记工作区。你的笔记始终保存为普通的 `.md`
文件。

> 注：下文链接的所有详细子文档（`docs/*.md`）目前均为英文。

![在 md-mode 中移动和升降级 Markdown 标题](docs/demo.gif)

[观看完整的 87 秒演示视频](docs/demo.mp4)。

## 依赖与安装

运行要求：

- Emacs 29.1 或更高版本
- [TextUI](https://github.com/yibie/textui) 0.7.0 或更高版本
- [Embark](https://github.com/oantolin/embark) 1.1 或更高版本（来自 GNU ELPA）

安装可选的本地工具后，还可在渲染视图中预览 LaTeX 数学公式、Mermaid、PlantUML、Graphviz
图表以及 Typst 片段；详见[渲染视图与 Obsidian 语法](docs/rendered-view.md#optional-math-and-diagram-previews)。

使用 `package-vc-install` 先安装 TextUI，再安装 `md-mode`：

```text
M-x package-vc-install RET https://github.com/yibie/textui RET
M-x package-vc-install RET https://github.com/yibie/md-mode RET
```

或者克隆两个仓库并加入 `load-path`：

```sh
git clone https://github.com/yibie/textui.git
git clone https://github.com/yibie/md-mode.git
```

```elisp
(add-to-list 'load-path "/path/to/textui")
(add-to-list 'load-path "/path/to/md-mode")
(require 'md-mode)
```

`straight.el` 用户：

```elisp
(use-package textui
  :straight (:type git :host github :repo "yibie/textui"))

(use-package md-mode
  :straight (:type git :host github :repo "yibie/md-mode")
  :mode ("\\.md\\'" . md-mode))
```

`md-mode` 默认不为笔记命令绑定快捷键。可以从下面这份配置开始：

```elisp
(use-package md-mode
  :mode ("\\.md\\'" . md-mode)
  :custom
  (md-notes-directory "~/notes/")
  ;; Optional: saving a note gives every block an ID, so any block
  ;; can be linked to without changing its note.
  (md-block-auto-id t)
  ;; Optional keys for today, new, switch, search and link to a block.
  (md-mode-command-prefix "C-c n")
  :config
  (md-embark-mode 1))

(use-package embark
  :bind ("C-." . embark-act))
```

## 快速上手

### 1. 打开笔记并切换视图

打开任意 `.md` 文件。`md-mode` 默认进入**编辑视图**（Edit view），缓冲区中保留原始
Markdown 文本并随输入实时渲染样式。按 `C-c C-v` 切换到只读的**渲染视图**（Rendered
view），隐藏标记符号、对齐列表并按窗口宽度折行表格；再次按 `C-c C-v` 还原为完全一致的可编辑源码。

![实时渲染样式的 Markdown 编辑视图](docs/images/edit-view.png)

*编辑视图：保留原始 Markdown 文本并实时显示样式。*

![同一篇 Markdown 笔记的渲染视图](docs/images/rendered-view.png)

*渲染视图（`C-c C-v`）：隐藏标记符号，呈现项目符号、对齐列表与样式块。*

### 2. 编辑标题、列表、任务、表格与链接

编辑视图中的常用按键：

| 按键 | 功能 |
|---|---|
| `TAB` / `S-TAB` | 折叠或展开标题、front matter、围栏代码块 / 切换整篇文档的折叠状态 |
| `C-RET` | 插入同级标题 |
| `M-Left` / `M-Right` | 升级或降级标题子树、减少或增加列表缩进、左右移动表格列 |
| `M-Up` / `M-Down` | 上下移动当前标题、列表项或表格行 |
| `M-RET` / `M-S-RET` | 续写列表项 / 插入未完成任务（`- [ ]`） |
| `C-c C-c` | 切换任务完成状态、对齐表格或运行围栏代码块 |
| `C-c \|` | 在表格外新建表格，在表格内对齐表格 |
| `C-c C-t` | 在侧边窗口开关实时标题目录（TOC） |
| `C-c C-l` / `C-c C-o` | 插入或编辑链接 / 打开光标处的链接 |
| `C-c C-v` | 在编辑视图与渲染视图之间切换 |

在渲染视图中，`SPC` 与 `DEL` 按页翻动，`n` 与 `p` 在标题间跳转，`g` 从源码重新渲染。完整按键列表见[快捷键与链接](docs/keys.md)。

### 3. 启用笔记目录并打开今日日记

按上方 `use-package` 示例，将 `md-notes-directory` 设为存放 `.md` 文件的本地目录。工作区视图仅在需要时按需构建本地可丢弃索引，不会在 Emacs 启动时扫描。

设置 `(setopt md-mode-command-prefix "C-c n")` 后，五个高频笔记命令会绑定到短快捷键：

| 按键 | 命令 | 说明 |
|---|---|---|
| `C-c n .` | `md-daily-today` | 打开今日日记（若不存在则创建未保存草稿） |
| `C-c n n` | `md-notes-new` | 新建未保存笔记 |
| `C-c n f` | `md-notes-switch` | 在工作区中切换笔记 |
| `C-c n /` | `md-notes-search` | 在工作区笔记中搜索字面文本 |
| `C-c n l` | `md-block-insert-link` | 插入指向工作区内任意块的链接 |

日记默认存放在 `daily/` 目录下（例如 `daily/2027-01-01.md`）。日历跳转、模板占位符和最近日记浏览视图详见[日记（Daily notes）](docs/daily-notes.md)。

### 4. 链接与嵌入块

按 `C-c n l`（`M-x md-block-insert-link`）可链接到工作区内的任意标题、段落或列表项。当 `md-block-auto-id` 设为 `t` 时，保存笔记会自动为每个块写入隐藏的 `<!-- md-block:... -->` 标识，此后链接该块时无需修改其所在笔记；否则会在首次链接该块时添加标识。

要在另一篇笔记中嵌入某块的实时只读摘录，将光标移至空段落，通过 `embark-act` 选择 **Insert embedded block**，再开启 **Toggle visual backlinks** 并按 `C-c C-v` 进入渲染视图。

![渲染视图中嵌入的嵌套列表和包含表格与代码块的标题节](docs/images/embedded-block.png)

*渲染视图中的嵌入块：嵌套列表以及包含表格和代码块的标题节。*

### 5. 用 Embark 对光标处的对象执行操作

绝大多数笔记与工作区命令没有全局快捷键。启用 `md-embark-mode` 后，在笔记或视图的任意位置按下你的 `embark-act` 快捷键（示例配置中为 `C-.`）：

- Embark 会识别光标处的对象（任务、标签、链接、标题、表格、代码块、公式、嵌入块或普通块）、当前笔记以及整个笔记目录；按 `embark-cycle` 可在它们之间切换。
- 每类对象都有单键操作（例如在块上按 `l` 复制块链接、按 `x` 移动块，在笔记目录上按 `.` 打开今日日记），按 `RET` 则按名称列出该对象的全部操作。
- 不使用 Embark 单键时，可运行 `M-x md-act` 按名称选择当前位置的可用操作，或运行 `M-x md-notes-command-menu` 浏览全部工作区命令。

## 更多功能

- [快捷键与链接](docs/keys.md) — 完整的编辑与阅读按键表、标题锚点与行号链接、Org 自定义链接类型。
- [渲染视图与 Obsidian 语法](docs/rendered-view.md) — 列表符号与对齐、自适应表格、折行、可选数学与图表预览，以及高亮、注释、脚注、Callout 和 `![[...]]` 嵌入语法。
- [自定义选项](docs/customization.md) — 完整选项参考表、标题缩放、CJK 字体回退、比例字体设置与 `C-c m` 快捷键配置示例。
- [Embark 操作集成](docs/embark.md) — 目标类型、`md-embark-…-map` 按键映射、`md-act` 与 `md-action-extra-commands` 扩展方法。
- [本地笔记工作区](docs/workspace.md) — 双链与未创建概念条目、属性数据库、看板、分组统计、命名视图与内嵌 `md-view` 查询、SQLite 索引及概念/块关系图。
- [日记（Daily notes）](docs/daily-notes.md) — 按日建档、日历跳转、最近日记流、日期链接与模板变量替换。
- [属性与任务管理](docs/properties.md) — 笔记与块属性、`md-schema` 类型定义、嵌套 `#a/b/c` 标签、行内任务控件、议程、月历与 TextUI 日程规划器。
- [块链接与跨笔记移动](docs/block-links.md) — 持久化块 ID、可视化反向链接、嵌入块、带恢复机制的跨笔记移动以及硬换行导出。
- [链接卡片与视频播放](docs/cards-and-media.md) — X、YouTube、GitHub 链接的行内卡片，以及基于 `mpv` 的 YouTube 播放与时间戳笔记。
- [运行代码块](docs/code-blocks.md) — 使用 Org Babel 运行围栏代码块并将输出保存在下方的 `result` 块中。
- [Typst 片段预览与导出](docs/typst.md) — 预览 Typst 代码块与 Markdown 公式，并将笔记导出为 `.typ` 或 `.pdf`。
- [白板引用（可选）](docs/whiteboard.md) — 配合 `excali-mode` 放置笔记/块卡片，并将连线写回为 Markdown 知识关系。
- [定位与 markdown-mode 对比](docs/scope-and-comparison.md) — 设计初衷、与 `markdown-mode` 的对比以及当前功能边界。

## 开发与许可证

运行 ERT 测试套件和了解基于 TextUI 的渲染器模块划分，见[开发说明](docs/development.md)。

`md-mode` 及其渲染器采用 GPLv3 或更高版本许可；详见 [LICENSE](LICENSE)。
