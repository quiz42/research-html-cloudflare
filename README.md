# research-html-cloudflare

一个兼容 [Agent Skills](https://agentskills.io/) 规范（goose、Claude 等）的通用 Skill，用于将技术调研沉淀为**离线自包含的单文件 HTML 总结报告**，并通过零依赖交互式脚本发布到 **Cloudflare Workers**（`*.workers.dev`）。

> An Agent Skill for researching a technical topic against verified sources, generating a polished self-contained HTML summary report, and publishing it to Cloudflare Workers (`*.workers.dev`) using a zero-dependency interactive script.

## 目录结构

```text
research-html-cloudflare/
├── SKILL.md                      # Agent Skill 主指令文件
├── scripts/
│   └── deploy-cf-worker.sh       # 交互式零依赖 Cloudflare Workers 部署脚本
├── README.md
└── LICENSE
```

## 工作流概览

1. **调研与事实验证**：先核查本地 CLI/环境/仓库事实，再查阅官方文档与源码，区分已验证与未验证结论。
2. **构建单文件 HTML 总结**：全部 CSS、JS、SVG 内联（无外部 CDN 依赖），支持浅色/深色主题、代码块一键复制、响应式布局与打印样式，并校验内联 JS 语法。
3. **发布到 Cloudflare**：
   - 默认通过 `scripts/deploy-cf-worker.sh` 直接调用 Cloudflare REST API 部署为 **Cloudflare Worker**（无需安装 `wrangler` 或 `npm`，仅依赖 `bash` 和 `python3`）。
   - 如果需要多静态资源的 **Cloudflare Pages**（`*.pages.dev`），`SKILL.md` 中也记录了切换说明。

## 安装 Skill

```bash
git clone https://github.com/quiz42/research-html-cloudflare.git \
  ~/.agents/skills/research-html-cloudflare
chmod +x ~/.agents/skills/research-html-cloudflare/scripts/deploy-cf-worker.sh
```

在 goose 中验证已被发现：

```bash
goose skills list
```

## 单独使用部署脚本

```bash
~/.agents/skills/research-html-cloudflare/scripts/deploy-cf-worker.sh <path-to-html> [worker-name]
```

运行后按提示输入：
1. **Cloudflare 登录邮箱**：使用 **API Token（推荐）** 时**直接回车留空**；使用 **Global API Key** 时填写登录邮箱。
2. **凭据**：静默输入（不回显、不落盘、不通过命令行参数传递）。脚本会自动清洗首尾空白、换行、引号及终端转义序列。
3. **Worker 名称**：仅允许小写字母、数字与连字符。

### 推荐的最小权限 API Token

在 Cloudflare Dashboard → **User settings → API credentials → API tokens → + Create token**：

- **自定义 Token（最小权限）**：
  - `Account` → `Account Settings` → **`Read`**
  - `Account` → `Workers Scripts` → **`Edit`**
  - **Account Resources**：`Include` → 目标账号（或 `All accounts`）
- **或使用 `Edit Cloudflare Workers` 模板**：
  - 编辑 **`Account policy`** 并显式勾选目标账号（避免 `Include` 为空）
  - 无需自定义域名时可删除 **`Zone policy`**

## 安全说明

- 脚本不会将凭据写入磁盘或打印到 stdout/stderr，退出时自动 `unset` 环境变量。
- 请勿在聊天记录、Git 提交或 Issue 中粘贴真实的 API Token / Global API Key。

## License

MIT
