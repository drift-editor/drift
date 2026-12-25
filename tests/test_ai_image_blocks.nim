import std/[json, strutils]
import ../src/services/ai_thread

proc check(cond: bool, msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

let initWithImg = %*{"capabilities": {"promptCapabilities": {"image": true, "audio": false}}}
let initNoImg = %*{"capabilities": {"promptCapabilities": {"image": false}}}
check(parseAcpImageCapSupported(initWithImg), "image capability parsed true")
check(not parseAcpImageCapSupported(initNoImg), "image capability false parsed")
check(not parseAcpImageCapSupported(%*{}), "missing promptCapabilities defaults false")

let imgs = @[AcpImagePart(mimeType: "image/png", data: "aGVsbG8="),
             AcpImagePart(mimeType: "image/jpeg", data: "d29ybGQ=")]
let blocksYes = buildAcpPromptBlocks("看下图", imgs, true)
check(blocksYes.kind == JArray and blocksYes.len == 3, "native image blocks appended when supported")
check(blocksYes[0]["type"].getStr() == "text" and blocksYes[0]["text"].getStr() == "看下图", "first block is text prompt")
check(blocksYes[1]["type"].getStr() == "image" and blocksYes[1]["mimeType"].getStr() == "image/png" and
      blocksYes[1]["data"].getStr() == "aGVsbG8=", "image block carries base64 data and mimeType")

let blocksNo = buildAcpPromptBlocks("看下图", imgs, false)
check(blocksNo.len == 1 and blocksNo[0]["type"].getStr() == "text", "fallback prompt contains only text block")
let fb = textWithImageFallback("看下图", @["/tmp/a.png", "/tmp/b.jpg"])
check(fb.contains("看下图") and fb.contains("/tmp/a.png") and fb.contains("/tmp/b.jpg"),
      "fallback text includes local image file paths")

echo "All AI image block tests passed!"
