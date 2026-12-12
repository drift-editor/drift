# Deep Research — Implementation Plan

## 概述

为 Drift 内置 AI Agent 新增 `deep-research` 调研工作流。用户提交调研主题后，AI 自动执行六阶段收敛流程（Brief→Plan→Research→Reflect→Write→Review），产出一份带引用的 Markdown 调研报告。

核心设计：**流程控制交给 Nim 代码，内容判断交给模型**。通过确定性 proc 编排保证调研路径不漂移，通过子 Agent 并行调用最大化信息覆盖，通过独立审阅保证引用质量。

---

## 架构定位

| 维度 | 设计 |
|------|------|
| **入口** | AI Panel 新增 `/deep-research` 命令，或通过 `web_search` 工具触发后自动升级 |
| **执行线程** | `ai_thread.nim` 中新增 `runDeepResearch()` proc，复用现有运行时 |
| **子 Agent** | 通过 `builtin_ai.nim` 的 `doAgenticChat()` 派发独立 LLM 调用，支持并行 |
| **检查点** | 工作区 `.drift/deep_research/` 目录下 JSON 文件，每个阶段边界保存 |
| **输出** | Markdown 报告，写入工作区 `research/` 目录，作为普通 Buffer 打开 |

---

## 涉及文件

| # | 文件 | 改动 |
|---|------|------|
| 1 | `src/services/deep_research.nim` | **新文件**：工作流编排主体 |
| 2 | `src/services/builtin_ai.nim` | 新增 `doAgenticChat*` 导出（如未导出）、新增 `DeepResearchTool` 类型 |
| 3 | `src/services/ai_thread.nim` | 新增 `amkDeepResearch` 消息类型；新增 `runDeepResearch()` 调用入口 |
| 4 | `src/ui/ai_panel.nim` | Chat 输入支持 `/deep-research` 命令触发 |
| 5 | `src/core/config.nim` | 新增 `deepResearchMaxDepth`、`deepResearchMaxAgents` 等配置项 |
| 6 | `tests/test_deep_research.nim` | **新文件**：单元测试 |

---

## 六阶段详解

### Phase 1: Brief（需求简报）

**职责**：将用户原始 query 转化为结构化研究简报。

**实现**：
```
用户输入 → 主 Agent 调用一次 doAgenticChat() → 产出 JSON brief
```

```nim
type
  ResearchBrief = object
    topic: string
    audience: string
    bounds: string          # 已知边界，避免重复调研
    structure: seq[string]  # 期望的报告章节结构
```

**Prompt 模板**：见附录 A

### Phase 2: Plan（研究规划）

**职责**：将 Brief 拆分为 3-5 个独立研究角度。

**实现**：
```
Brief → 主 Agent 调用 doAgenticChat() → 产出 ResearchAngles
```

```nim
type
  ResearchAngle = object
    id: string
    title: string
    query: string           # 给子 Agent 的 prompt
    tools: seq[string]      # 该角度需要的工具: ["web_search"]
    sources: seq[string]    # 推荐搜索 query 列表

  ResearchPlan = object
    angles: seq[ResearchAngle]
```

**角度拆分原则**：
- 每个角度必须是独立可调研的，减少子 Agent 间依赖
- 角度数控制在 3-5，对应并行子 Agent 数量

**Prompt 模板**：见附录 B

### Phase 3: Research（并行研究）

**职责**：将每个角度派发给独立子 Agent，并行执行搜索→提取→标注。

**实现**：
```nim
proc runParallelResearch(angles: seq[ResearchAngle]): seq[AngleFindings] =
  var futures: seq[tuple[angle: ResearchAngle, task: Task[AngleFindings]]]
  for angle in angles:
    futures.add (angle, spawn researchAngle(angle))
  for (angle, task) in futures:
    result.add ^task
```

每个子 Agent 循环（最大 N 轮）：
```
用户 query (角度 prompt)
  → LLM 调用 web_search(query)
  → 解析搜索结果
  → 提取关键事实 + 标注引用
  → [如果信息不足] 换搜索query 继续
  → 返回结构化 findings
```

**子 Agent 配置**：
- Model: `aiLightweightModel`（轻量模型即可，搜索为主）
- Max iterations: 10 轮（搜索→提取 循环）
- 每轮必须输出 `SearchAction` + `ExtractedFinding`

**输出结构**：
```nim
type
  CitedFinding = object
    text: string
    sourceUrl: string
    sourceTitle: string
    confidence: float     # 0.0 - 1.0

  AngleFindings = object
    angleId: string
    findings: seq[CitedFinding]
```

**Prompt 模板**：见附录 C

### Phase 4: Reflect（反思补缺）

**职责**：审查 findings 覆盖度，识别缺口，必要时补充调研。

**实现**：
```
所有 AngleFindings → 主 Agent 调用 doAgenticChat() → 产出 Reflection
```

```nim
type
  Reflection = object
    coverage: float          # 0.0-1.0 总体覆盖度
    gaps: seq[string]        # 缺口描述
    conflicts: seq[string]   # 矛盾点
    needsMoreResearch: bool
    followupAngles: seq[ResearchAngle]  # 补充调研角度
```

**决策逻辑**（确定性代码，不依赖模型判断）：
```nim
proc shouldReresearch(reflection: Reflection, maxRound: int): bool =
  if currentRound >= maxRound: return false
  if reflection.coverage >= 0.85 and not reflection.needsMoreResearch: return false
  return true
```

- 反射最多 2 轮（`maxReflectionRounds = 2`）
- 每轮生成不超过 2 个补充角度
- `coverage < 0.7` 必须补充

**Prompt 模板**：见附录 D

### Phase 5: Write（报告撰写）

**职责**：将所有 findings 整合为单一连贯 Markdown 报告。

**实现**：
```
所有 Findings + Brief.structure → 主 Agent 调用 doAgenticChat() → Markdown
```

**关键要求**：
- 按 Brief.structure 组织章节
- 每个论断内联引用 `[1]` `[2]`，脚注形式列出来源
- 同质发现去重合并
- Token 预算：合并后 findings 如果超过 60% 上下文窗口，分批撰写后拼接

**Prompt 模板**：见附录 E

### Phase 6: Review（冷审引用）

**职责**：独立 Agent 审查报告引用质量，标记问题。

**实现**：
```
最终报告 → 新子 Agent 调用 doAgenticChat() → ReviewResult
```

```nim
type
  CitationIssue = object
    citationIndex: int
    issue: string          # "dead link" | "content mismatch" | "unverified"

  ReviewResult = object
    passed: bool
    issues: seq[CitationIssue]
    summary: string
```

**审阅规则**（确定性代码）：
```nim
# 抽样检查引用可访问性（引用数 > 20 时抽样 30%）
let sampleSize = max(5, findings.len * 30 div 100)
# 每个 issue 调用 web_search 验证真实性
# 通过阈值：≥ 80% 被检引用通过验证
```

**不通过时的处理**：返回 Reflect 阶段生成补充角度，或标记问题引用为 "unverified"。

---

## 检查点与断点续跑

### 检查点格式

```nim
type
  DeepResearchCheckpoint = object
    version: int
    query: string
    phase: string           # "plan" | "research" | "reflect" | "write" | "review"
    brief: ResearchBrief
    plan: seq[ResearchAngle]
    findings: seq[AngleFindings]
    reflection: Reflection
    report: string
    review: ReviewResult
    updatedAt: float        # epochTime()
```

### 保存/恢复位置

```
.drift/deep_research/
├── checkpoint.json
├── brief.json
├── plan.json
├── findings/
│   ├── angle_1.json
│   ├── angle_2.json
│   └── ...
├── report_draft.md
└── review.json
```

### 状态机

```
        ┌──────────────────────────────────┐
        │          用户输入 query          │
        └──────────────┬───────────────────┘
                       ▼
        ┌──────────────────────────────────┐
        │  Phase 1: Brief                 │  save→brief.json
        └──────────────┬───────────────────┘
                       ▼
        ┌──────────────────────────────────┐
        │  Phase 2: Plan                  │  save→plan.json
        └──────────────┬───────────────────┘
                       ▼
        ┌──────────────────────────────────┐
        │  Phase 3: Research (parallel)    │  save→findings/*.json
        └──────────────┬───────────────────┘
                       ▼
        ┌──────────────────────────────────┐
        │  Phase 4: Reflect               │  save→reflection
        └──────┬───────────────────────────┘
               │ coverage < 0.85? ──(yes)──→ Phase 3
               │ (no, or max 2 rounds)
               ▼
        ┌──────────────────────────────────┐
        │  Phase 5: Write                 │  save→report_draft.md
        └──────────────┬───────────────────┘
                       ▼
        ┌──────────────────────────────────┐
        │  Phase 6: Review                │  save→review.json
        └──────┬───────────────────────────┘
               │ passed? ──(no)──→ Phase 4
               │ (yes)
               ▼
        ┌──────────────────────────────────┐
        │  输出 report.md → 工作区 Buffer  │
        └──────────────────────────────────┘
```

### 恢复时重置到对应阶段重试

```nim
proc loadCheckpoint(): DeepResearchCheckpoint =
  let path = workspaceRoot / ".drift/deep_research/checkpoint.json"
  if fileExists(path):
    result = readFile(path).fromJson(DeepResearchCheckpoint)
```

---

## UI 交互

### 触发方式

1. **命令触发**：AI Panel 输入 `/deep-research <topic>`
2. **按钮触发**：AI Panel 工具栏新增 "Deep Research" 按钮（或通过命令面板）
3. **自动升级**：当用户连续手动调用 `web_search` > 3 次时，提示是否升级为 deep-research

### 进度展示

在 Thinking 区域流式展示阶段进度：

```
🔬 Deep Research: 5 stages
[████████░░░░░░░░] Research (3/4 angles completed)
  ✓ Angle 1: Workflow architecture ✓
  ✓ Angle 2: Sub-agent scheduling ✓
  ⟳ Angle 3: Citation verification...
  ○ Angle 4: Checkpoint mechanism
```

### 输出

报告写入 `workspace/research/<topic>.md` 并在编辑器以新 Buffer 打开。

---

## 配置项

```nim
# config.json 新增
deepResearchEnabled: bool = true
deepResearchMaxAngles: int = 5        # 最多并行角度数
deepResearchMaxRounds: int = 2         # Reflect 最大轮次
deepResearchMaxIterations: int = 10   # 每个子 Agent 搜索→提取循环最大次数
deepResearchModelProvider: string = "" # 为空则用 lightweight model
deepResearchModel: string = ""
```

---

## 依赖

- **web_search**：已实现（puppy + DuckDuckGo）
- **doAgenticChat**：已存在，需确保导出（加 `*`）
- **parallel/spawn**：Nim 标准库 `threadpool` 或 `chronos` async
- **JSON 序列化**：`std/json` 已使用

---

## 后续扩展（可选）

- [ ] 支持 arXiv Skill（学术论文源）
- [ ] 支持 GitHub Skill（代码仓调研）
- [ ] `fact-check` 工作流串联（对 deep-research 产出做对抗验证）
- [ ] 用户中途审查/干预（非 fire-and-forget 模式）
- [ ] 定时调研（cron 模式，周期性产出报告）
- [ ] 调研历史与复用（已有 research 结果缓存）

---

## 附录：Prompt 模板

### A. Brief Prompt

```
You are a research assistant. Given the user's research query below,
produce a structured research brief in JSON format.

Format:
{
  "topic": "string",
  "audience": "who will read this",
  "bounds": "what is already known / out of scope",
  "structure": ["Section 1 title", "Section 2 title", "..."]
}

User query: {query}

Return ONLY valid JSON, no markdown fences.
```

### B. Plan Prompt

```
You are a research planner. Based on the following research brief,
break the topic into 3-5 independent research angles. Each angle
must be self-contained — a single sub-agent should be able to
research it without depending on others' results.

Brief: {brief_json}

Format:
{
  "angles": [
    {
      "id": "angle_1",
      "title": "Angle title",
      "query": "Prompt for the sub-agent researching this angle",
      "tools": ["web_search"],
      "sources": ["search query 1", "search query 2"]
    }
  ]
}

Return ONLY valid JSON.
```

### C. Research Sub-Agent Prompt

```
You are a research sub-agent. Your task is to investigate the
following angle and return structured findings with citations.

Research angle: {angle.title}
Topic: {brief.topic}

Instructions:
1. Use web_search to gather information
2. Extract key facts, data, and insights
3. EVERY finding must include: source URL and source title
4. Rate confidence 0.0-1.0 for each finding
5. Stop after {max_iterations} search rounds
6. Return findings in this format:

{
  "angleId": "{angle.id}",
  "findings": [
    {
      "text": "Fact or insight...",
      "sourceUrl": "https://...",
      "sourceTitle": "Page title",
      "confidence": 0.85
    }
  ]
}

Return ONLY valid JSON.
```

### D. Reflect Prompt

```
You are a research reviewer. Review the following findings from
all research angles and identify gaps, conflicts, and coverage issues.

Research topic: {brief.topic}
Expected structure: {brief.structure}
Collected findings: {all_findings_json}

Return JSON:
{
  "coverage": 0.0-1.0,
  "gaps": ["missing aspect 1", "missing aspect 2"],
  "conflicts": ["conflict between angle_1 and angle_3: ..."],
  "needsMoreResearch": true/false,
  "followupAngles": [] // max 2
}

Return ONLY valid JSON.
```

### E. Write Prompt

```
You are a technical writer. Write a comprehensive research report
in Markdown based on the following findings.

Topic: {brief.topic}
Target audience: {brief.audience}
Expected structure: {brief.structure}

Collected findings (with [citation_index]):
{formatted_findings}

Instructions:
1. Follow the expected structure
2. Use inline citations like [1], [2] referencing the findings list
3. At the end, include a "## References" section listing all cited URLs
4. Merge duplicate findings; keep the most authoritative source
5. Write in a professional, objective tone
6. Do NOT fabricate information not present in the findings
```
