// 截图历史索引事务探针（回归 P1-4 索引写失败静默丢历史）：
// 预置 30 条历史 → 制造 index.json 写入失败（同名路径替换成目录）→ 记录第 31 张：
//   · 必须回调 onFailure，不得回调成功 completion
//   · 内存索引回滚到 30 条，最旧 PNG 未被淘汰删除
//   · 新写入但未入索引的 PNG 已回滚清理，目录里不留下孤儿 PNG
// 恢复正常索引后再记一张：正常淘汰第 31 张成功、最旧 PNG 被删、重启后索引与磁盘一致。
//
//      run_probe history_transaction_probe Sources/History/CaptureHistory.swift Sources/Export/ImageEncode.swift
import Cocoa

setbuf(stdout, nil)

var failures = 0
var count = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    count += 1
    print("  \(ok ? "✅" : "❌") \(label)\(detail.isEmpty ? "" : "  → \(detail)")")
    if !ok { failures += 1 }
}

func pump(until timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
    return condition()
}

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent("aisnap-history-tx-\(UUID().uuidString)", isDirectory: true)
defer { try? fm.removeItem(at: dir) }

let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                    bytesPerRow: 64 * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(NSColor.blue.cgColor)
ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
let image = ctx.makeImage()!

let history = CaptureHistory(directory: dir)
var completed = 0
for _ in 0..<CaptureHistory.maximumEntries {
    history.record(image, pixelScale: 2, completion: { completed += 1 })
}
check("前置：预置满 30 条历史并全部落盘",
      pump(until: 20) { completed == CaptureHistory.maximumEntries && history.entries().count == 30 },
      "completed=\(completed) entries=\(history.entries().count)")

let indexURL = dir.appendingPathComponent("index.json")
let baselineEntries = history.entries()
let oldestName = baselineEntries.last!.fileName

// 故障注入：index.json 变成同名目录，原子替换文件必然失败
try fm.removeItem(at: indexURL)
try fm.createDirectory(at: indexURL, withIntermediateDirectories: false)

var ok31 = false
var fail31 = false
history.record(image, pixelScale: 2,
               completion: { ok31 = true },
               onFailure: { fail31 = true })
_ = pump(until: 10) { ok31 || fail31 }

check("索引写失败：触发 onFailure，绝不回调成功 completion",
      fail31 && !ok31, "onFailure=\(fail31) completion=\(ok31)")
check("索引写失败：内存索引回滚为原 30 条且顺序不变",
      history.entries().map(\.id) == baselineEntries.map(\.id))
check("索引写失败：最旧淘汰文件未被删除",
      fm.fileExists(atPath: dir.appendingPathComponent(oldestName).path))
let pngsAfterFailure = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
    .filter { $0.pathExtension == "png" } ?? []
check("索引写失败：未入索引的新 PNG 已回滚清理（目录恰好 30 个 PNG）",
      pngsAfterFailure.count == CaptureHistory.maximumEntries,
      "pngCount=\(pngsAfterFailure.count)")

// 恢复正常索引文件，验证事务恢复后仍能正常记录与淘汰
try fm.removeItem(at: indexURL)
let restoredData = try JSONEncoder().encode(baselineEntries)
try restoredData.write(to: indexURL, options: .atomic)

var recoveredOK = false
history.record(image, pixelScale: 2, completion: { recoveredOK = true })
_ = pump(until: 10) { recoveredOK }
let entriesAfter = history.entries()
let diskEntries = CaptureHistory(directory: dir).entries()
check("恢复后记录第 31 张：正常成功并淘汰最旧项",
      recoveredOK && entriesAfter.count == CaptureHistory.maximumEntries
          && !entriesAfter.contains(where: { $0.fileName == oldestName }))
check("恢复后重启加载：索引 30 条且最旧 PNG 已同步删除",
      diskEntries.count == CaptureHistory.maximumEntries
          && !fm.fileExists(atPath: dir.appendingPathComponent(oldestName).path))

print("\n========================================")
print("通过 \(count - failures) 项，失败 \(failures) 项")
exit(failures == 0 ? 0 : 1)
