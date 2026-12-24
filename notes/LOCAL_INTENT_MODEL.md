# 本地意图分类模型选型与 tract 实测报告

## 结论

选用 **`BAAI/bge-small-zh-v1.5`**（4 层 BERT，24M 参数，hidden size 512，输出 512 维向量），权重通过**纯权重静态 QDQ int8** 方式转成 ONNX，用项目自有的纯 Nim ONNX 运行时 **`tract`**（位于 `~/nim-works/tract`）在本地 CPU 上跑意图分类，用于替代 `src/services/prompt_complexity.nim` 中仅支持英文关键词 + 长度的启发式打分。

- 加进 `drift` 可执行文件的体积增量：**约 2.2 MiB**（`tract` 代码 + 纯 Nim WordPiece 分词 + 分类头代码）。
- 放在 `resources/models/` 里的模型与词表文件增量：**约 22.9 MiB（约 24 MB）**。
- 不需要打包任何外部 C/C++/Rust 动态库（`tract` 运行时通过 `dlopen` 使用系统 BLAS）。

## 为什么不选 ModernBERT / mmBERT / multilingual-e5

Drift 的用户 prompt 中英文混合，且模型体积是关键约束。候选模型对比（权重体积来自 Hugging Face 镜像实测 `Content-Length`，tokenizer 为实测字节数）：

| 模型 | 量化权重文件体积 | Tokenizer 文件 | 中文支持 | 在 `tract` 上的兼容情况 |
|---|---|---|---|---|
| `answerdotai/ModernBERT-base`（149M 参数） | FP32 safetensors **570.9 MB**；int8 约 150 MB | 数 MB（256k BPE 词表） | 弱（训练语料仅英文 + 代码） | 未验证（RoPE 导出的算子链较长） |
| `jhu-clsp/mmBERT-small`（多语言 ModernBERT，140M 参数） | `onnx-community/mmBERT-small-ONNX` 量化 ONNX **136.06 MB** | `tokenizer.json` **16.71 MB** | 好 | 体积过大，出局 |
| `intfloat/multilingual-e5-small`（118M 参数） | int8 ONNX **112.83 MB** | `tokenizer.json` **16.29 MB** | 好 | 体积过大，出局 |
| `BAAI/bge-small-zh-v1.5`（4 层 BERT，24M 参数） | QDQ int8 **22.76 MiB**（23.87 MB） | `vocab.txt` **0.10 MiB**（仅 21,128 词） | 中文为主、兼顾英文 | **已实测完整跑通推理** |

## 关键坑与解决方案

1. **现成的 Transformers.js 量化模型不能直接用。**
   `Xenova/bge-small-zh-v1.5` 仓库里的 `onnx/model_quantized.onnx`（22.90 MB）包含 `DynamicQuantizeLinear`（动态激活量化），`tract` 加载时报错：
   `onnx: unsupported operator 'DynamicQuantizeLinear'`。
2. **只量化 MatMul/Gemm 权重不够。**
   第一次尝试只量化 `MatMul`/`Gemm` 的 2D 权重，生成的模型仍有 54 MB——因为 BERT 的词嵌入表 `word_embeddings`（`21128 × 512` ≈ 1080 万参数，f32 约 43 MB）走的是 `Gather` 而不是 `MatMul`。
3. **正确转换方式：纯权重 QDQ int8。**
   - 对官方 FP32 `model.onnx` 中**所有维度 ≥ 2 的 initializer**（27 个，包含 MatMul/Gemm 权重和词嵌入表）做逐张量对称 int8 量化（`scale = max_abs / 127`，`zero_point = 0`）。
   - 每个 int8 常量通过静态 `QuantizeLinear` / `DequantizeLinear` 节点接回图里（QDQ 模式），激活保持 f32，不引入 `DynamicQuantizeLinear` 或 `MatMulInteger`。
   - 保留原模型 opset（**opset 11**）和 IR 版本不升级（模型里的 `Unsqueeze` 等节点是旧版属性形式，强升 opset 13 会触发 schema 校验失败）。
   - `tract` 在 `intoRunnable()` 常量折叠阶段会对全常量输入的纯算子调用 `evalOp`，因此 `DequantizeLinear(Const int8)` 在加载优化时自动折叠成 f32 常量张量，后续 `Gather`、`MatMul` 全部按 f32 正常执行。
   - FP32 原模型（90.46 MB）本身也能在 `tract` 直接跑通，仅作为转换底模，不随应用分发。

## 体积实测（精确数字）

测试环境：macOS arm64，Nim 2.2.12，编译参数 `-d:release -d:danger --mm:arc --passL:-s`。

### 可执行文件

| 产物 | 精确字节数 | 说明 |
|---|---|---|
| Hello World 基线 | 51,144 B（0.05 MiB） | 仅 `echo` |
| 链入 `tract` 完整推理链路的测试程序 | 2,353,496 B（2.24 MiB） | 包含 `loadOnnx` / `analyse` / `intoRunnable` / `spawnState` / `run` |
| **`tract` 代码净增量** | **2,302,352 B（约 2.19 MiB）** | 加上纯 Nim WordPiece 分词与线性分类器代码后总计约 **2.2 MiB** |

作为参照：当前仓库内 `drift`（debug）为 8.9 MB，`drift-release` 为 4.4 MB。`tract` 通过 `dlopen` 解析 `Accelerate.framework`（macOS）或 OpenBLAS，无需额外链接或打包 BLAS 库。

### 分发资源文件（不嵌入二进制）

`nimpacker/post_build.nims` 会把 `resources/` 目录整体拷入各平台的应用包（macOS 拷到 `Contents/Resources/resources`，Windows 拷到可执行文件旁的 `resources/`），运行时通过 `src/utils/resources.nim` 的 `resourceDir()` 查找。模型和词表直接放入 `resources/models/` 即可。

| 文件 | 精确字节数 | 说明 |
|---|---|---|
| `model_qdq_int8.onnx` | 23,866,465 B（**22.76 MiB**） | 纯权重 QDQ int8 权重 |
| `vocab.txt` | 109,540 B（**0.10 MiB**） | BERT WordPiece 词表；无需分发 429 KB 的 `tokenizer.json` |
| 分类器参数 | 约 16–50 KB | 例如 8 个意图 × 512 维线性分类矩阵（16 KB）或几十条示例原型向量 |

**合计**：二进制 **+约 2.2 MiB**；分发包总大小 **+约 22.9 MiB（约 24 MB）**。

**运行时内存注意**：由于 `tract` 将 QDQ 折叠成 f32 权重进行计算，磁盘占 23 MB，加载进内存后权重占用约 **90 MB f32**。应在用户首次触发 `auto` 模式（或 AI 请求）时才懒加载模型，避免占用启动内存和拖慢冷启动。

## 性能与语义实测结果（在 `tract` 上真跑）

### 推理延迟（Accelerate BLAS，CPU）

| 输入规模 | 延迟中位数 | 吞吐 |
|---|---|---|
| 1 条 prompt，32 token（batch=1, seq=32） | **7.78 ms**（min 7.40 ms） | ~128 次/秒 |
| 8 条 prompt 一批，每条 128 token（batch=8, seq=128） | **102.3 ms**（整批） | ~9.7 批/秒 |

单条消息发送前做一次意图分类只需约 8 ms，完全不会阻塞交互。

### 余弦相似度（mean pooling + L2 归一化，基于 tract 输出）

测试了 4 组中英文对应意图（rename / translate / refactor / commit）：

- 中文不同意图之间余弦相似度约 **0.33–0.40**，区分度良好。
- 跨语言同义意图（英文 vs 中文）余弦相似度约 **0.55–0.66**，例如：
  - `"rename this variable to foo"` ↔ `"把变量名改成foo"`：**0.634**（对比无关对均值 0.507）。
  - `"translate this comment to English"` ↔ `"把这段注释翻译成英文"`：**0.664**（无关对均值 0.470）。
  - `"refactor ... async concurrency ... deadlock"` ↔ `"重构这个异步并发模块，修复潜在的死锁问题"`：**0.545**（无关对均值 0.470）。
  - `"write a commit message for my changes"` ↔ `"帮我写一条 git 提交信息"`：**0.562**（无关对均值 0.551，区分度很弱）。

**用法结论**：`bge-small-zh-v1.5` 的中英跨语言对齐能力一般，不要用纯英文原型向量直接做零样本跨语言匹配。正确做法是：

- **每个意图类别同时准备若干中文和英文示例向量**，构造该类的混合质心（或用这些双语标注示例训练一个 512 维线性分类器 / 逻辑回归）；
- 推理时计算 prompt 向量与各意图质心的余弦相似度（或线性分类得分）取最大值；
- 这不需要微调编码器本身，分类头训练/统计在本地秒级完成。

## 建议的落地步骤

1. 在 `tools/` 添加 QDQ int8 转换脚本（依赖 Python `onnx` + `numpy`），输入官方 FP32 `model.onnx`，输出 `resources/models/bge_small_zh_qdq_int8.onnx`；同时拷入 `vocab.txt`。
2. 在 Drift 中添加纯 Nim WordPiece 分词器（基于 `vocab.txt` 的 `Table[string, int]`，中文按单字切分，英文按 `##` 子词最长匹配，截断到合理长度如 128–256 token）。
3. 编写 `tract` 推理封装：懒加载 `model_qdq_int8.onnx`，`analyse()` + `intoRunnable()` + `spawnState()`，对 `last_hidden_state` 按 `attention_mask` 做 mean pooling 与 L2 归一化。
4. 用双语示例构建意图类别（如 `commit_message`、`explain_code`、`translate`、`rename_format`、`refactor_arch`、`debug_review`、`small_talk` 等）的质心表，计算余弦相似度做路由决策，并保留手动指定 `lightweight` / `heavyweight` 预设的优先级与模型禁用检查（`isModelEnabled`）。
