# Web Search Tool — Implementation Plan

## Overview

为内置 AI Agent 新增 `web_search` 工具，使 AI 能搜索互联网获取外部信息。使用 DuckDuckGo Instant Answer API（免费，无需 API key），通过 `puppy` 库发起 HTTP 请求。

## 涉及文件

| # | 文件 | 改动 |
|---|------|------|
| 1 | `drift.nimble` | 新增依赖 `puppy` |
| 2 | `src/services/builtin_ai.nim` | `builtinToolDefs` 增加 `web_search` 工具定义；新增 `webSearch` 实现函数 |
| 3 | `src/services/ai_thread.nim` | `summarizeToolCall` 增加 `web_search` 分支；`executeBuiltinTool` 增加 `web_search` 分支 |
| 4 | `src/utils/search_engine.nim` | （可选）抽象搜索接口，便于未来切换搜索引擎 |

## 详细步骤

### Step 1 — 添加 puppy 依赖 (`drift.nimble`)

```nim
requires "puppy >= 0.5"
```

### Step 2 — 定义工具 schema (`src/services/builtin_ai.nim`)

在 `builtinToolDefs` 的 read-only 段（`git_diff` 之后，`if planMode: return` 之前）新增：

```nim
("web_search", "Search the web and return results as JSON. Use this for looking up documentation, error messages, APIs, or any information not available locally.",
  %*{"type": "object",
     "properties": {
       "query": {"type": "string", "description": "Search query string."}
     },
     "required": ["query"]})
```

同时在文件顶部新增 `puppy` import 和 `webSearch` 函数实现：

```nim
import puppy

proc webSearch(query: string): string =
  let encoded = encodeUrl(query)
  let url = "https://api.duckduckgo.com/?q=" & encoded & "&format=json&no_html=1&skip_disambig=1"
  let resp = fetch(url)
  let body = parseJson(resp.body)
  var results: seq[string]
  let heading = body{"Heading"}.getStr()
  if heading.len > 0:
    results.add("**" & heading & "**")
  let abstract = body{"Abstract"}.getStr()
  if abstract.len > 0:
    results.add(abstract)
    let source = body{"AbstractURL"}.getStr()
    if source.len > 0:
      results.add("Source: " & source)
  let answer = body{"Answer"}.getStr()
  if answer.len > 0:
    results.add("Answer: " & answer)
  let defn = body{"Definition"}.getStr()
  if defn.len > 0:
    results.add("Definition: " & defn)
  if body{"RelatedTopics"}.kind == JArray:
    for topic in body{"RelatedTopics"}:
      let text = topic{"Text"}.getStr()
      let firstUrl = topic{"FirstURL"}.getStr()
      if text.len > 0:
        results.add("- " & text & (if firstUrl.len > 0: " (" & firstUrl & ")" else: ""))
      if results.len >= 10: break
  if results.len == 0:
    return "(no results found for: " & query & ")"
  return results.join("\n\n")
```

### Step 3 — 实现工具执行 (`src/services/ai_thread.nim`)

**`summarizeToolCall`** 新增：

```nim
of "web_search": "Searching web for '" & args{"query"}.getStr() & "'"
```

**`executeBuiltinTool`** 新增 `of "web_search"` 分支（放在 `find_files` 之后）：

```nim
of "web_search":
  let query = args{"query"}.getStr()
  if query.len == 0: return ("Error: 'query' is required.", @[], false, "", "", "")
  try:
    let out = webSearch(query)
    return (if out.len > MaxToolResultChars: out[0..<MaxToolResultChars] else: out, @[], false, "", "", "")
  except CatchableError as e:
    return ("Error: web search failed: " & e.msg, @[], false, "", "", "")
```

### Step 4 — 编译验证

```powershell
nimble build
```

## 设计决策

| 决策 | 理由 |
|------|------|
| **DuckDuckGo API** | 免费、无需 API key、返回结构化 JSON |
| **puppy** 做 HTTP | 用户指定；跨平台、API 简洁 |
| **Plan Mode 可用** | `web_search` 是只读操作，不修改工作区 |
| **搜索只在 `builtin_ai.nim` 内实现** | 保持简单，避免过度抽象。后续如有需要可抽到 `search_engine.nim` |

## 后续扩展（可选）

- [ ] 支持 `num_results` 参数控制返回条数
- [ ] 添加 Brave Search API 作为备选（需 API key 配置项）
- [ ] 搜索结果缓存，避免重复请求
