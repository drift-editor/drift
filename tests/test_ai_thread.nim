import std/[os, times, options, strutils]
import ../src/services/ai_thread
import ../src/core/config

proc assertEq[T](a, b: T, msg: string = "") =
  if a != b:
    echo "FAIL: ", msg, " expected ", b, " got ", a
    quit(1)

# --- isPathInsideWorkspace ---
let root = getTempDir() / "drift_ai_workspace_test"
removeDir(root)
createDir(root)
let nested = root / "sub" / "dir"
createDir(nested)
let fileInside = root / "file.txt"
writeFile(fileInside, "inside")

assertEq(isPathInsideWorkspace(fileInside, root), true, "file inside workspace")
assertEq(isPathInsideWorkspace(nested, root), true, "dir inside workspace")
assertEq(isPathInsideWorkspace(root / "../outside", root), false, "path outside workspace")
assertEq(isPathInsideWorkspace(root & "-evil", root), false, "prefix attack outside workspace")

# Relative paths
setCurrentDir(root)
assertEq(isPathInsideWorkspace("file.txt", root), true, "relative file inside")
assertEq(isPathInsideWorkspace("../outside", root), false, "relative outside")

# Trailing slashes
assertEq(isPathInsideWorkspace(fileInside, root & "/"), true, "root with trailing slash")

# --- transient ACP error detection ---
assertEq(isTransientAcpError("Internal error: OpenCode service failure"), true,
         "OpenCode service failure is retryable")
assertEq(isTransientAcpError("Internal service failure"), true,
         "internal service failure is retryable")
assertEq(isTransientAcpError("connection refused"), true,
         "connection refused is retryable")
assertEq(isTransientAcpError("session not found"), false,
         "session not found is not retryable")
assertEq(isTransientAcpError("invalid params"), false,
         "invalid params is not retryable")

# --- buildAICommand ---
var cfg = defaultConfig()
cfg.aiAgent = "opencode"
let opencodeCmd = buildAICommand(cfg)
assertEq(opencodeCmd.error, "", "opencode command has no error")
if opencodeCmd.cmd.endsWith("npx"):
  assertEq(opencodeCmd.args, @["-y", "opencode-ai", "acp"],
           "opencode npx fallback args")
else:
  assertEq(opencodeCmd.args, @["acp"], "installed opencode uses acp arg")

# --- resolveAgentBinary searches fallback install directories ---
let binDir = getTempDir() / "drift_agent_bin_test"
removeDir(binDir)
createDir(binDir)
let fakeAgent = binDir / ("fake-agent" & ExeExt)
writeFile(fakeAgent, "#!/bin/sh\n")
assertEq(resolveAgentBinary("fake-agent", searchDirs = @[binDir]),
         fakeAgent, "resolver finds agent outside PATH")
assertEq(resolveAgentBinary("missing-agent-xyz", searchDirs = @[binDir]), "",
         "resolver returns empty when agent is absent")

# --- custom command parsing keeps quoted paths ---
cfg = defaultConfig()
cfg.aiAgent = "custom"
cfg.aiCommand = "\"/opt/My Agents/agent\" --flag value"
let customCmd = buildAICommand(cfg)
assertEq(customCmd.error, "", "quoted custom command parses")
assertEq(customCmd.cmd, "/opt/My Agents/agent", "quoted executable path is preserved")
assertEq(customCmd.args, @["--flag", "value"], "custom args preserved")

# --- claude missing bridge gives an actionable message ---
cfg = defaultConfig()
cfg.aiAgent = "claude"
let claudeCmd = buildAICommand(cfg)
if claudeCmd.cmd.len == 0:
  assert "claude-code-acp" in claudeCmd.error, "claude error names the bridge"
  assert "npm install -g @anthropic-ai/claude-code-acp" in claudeCmd.error,
         "claude error includes install hint"
else:
  assert claudeCmd.cmd.endsWith("claude-code-acp"), "claude uses the ACP bridge"

cfg.aiAgent = "unsupported_provider"
cfg.aiModel = "gpt-4"
var wsThread = newAIThread(cfg, root)
assertEq(wsThread.workspaceRoot, absolutePath(root),
         "newAIThread carries explicit workspace root")
wsThread.shutdown()

# --- newAIThread unsupported-provider path produces an error response ---
cfg.aiAgent = "unsupported_provider"
cfg.aiAgent = "unsupported_provider"
cfg.aiModel = "gpt-4"
var thread = newAIThread(cfg)
var foundError = false
var deadline = epochTime() + 2.0
while epochTime() < deadline:
  let resp = thread.getResponse()
  if resp.isSome:
    if resp.get().kind == amkError:
      foundError = true
      assert "Unsupported AI provider" in resp.get().error, "expected unsupported provider error"
      break
    else:
      echo "Unexpected response: ", resp.get().kind
  sleep(10)
assertEq(foundError, true, "unsupported provider reported as error")
thread.shutdown()

# Kimi provider starts without immediate error (we won't wait for ready; just verify construction)
cfg.aiAgent = "kimi"
var thread2 = newAIThread(cfg)
thread2.shutdown()

echo "All AI thread tests passed!"
