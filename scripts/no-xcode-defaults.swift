// Every file type whose default app is Xcode gets Cursor instead (Xcode claims .py, .json, .yaml, … on install),
// so `open file.py` and Cmd-clicks never start Xcode. Run: swift scripts/no-xcode-defaults.swift
import AppKit
import UniformTypeIdentifiers

let exts = ["py", "json", "yaml", "yml", "swift", "c", "h", "cpp", "hpp", "cc", "m", "mm", "plist", "xml", "rb",
            "strings", "xcconfig", "txt", "md", "sh", "zsh", "js", "ts", "css", "toml", "pl", "php", "lua"]
let ws = NSWorkspace.shared
guard let cursor = ws.urlForApplication(withBundleIdentifier: "com.todesktop.230313mzl4w4u92") else {
  print("Cursor not installed"); exit(1)
}
var failed = false
for ext in exts {
  guard let t = UTType(filenameExtension: ext), ws.urlForApplication(toOpen: t)?.lastPathComponent == "Xcode.app" else { continue }
  let done = DispatchSemaphore(value: 0)
  ws.setDefaultApplication(at: cursor, toOpen: t) { err in
    if let err { print("\(ext): \(err.localizedDescription)"); failed = true } else { print(".\(ext) → Cursor") }
    done.signal()
  }
  done.wait()
}
// Self-check: nothing on the list may still open in Xcode.
let left = exts.filter { UTType(filenameExtension: $0).flatMap { ws.urlForApplication(toOpen: $0) }?.lastPathComponent == "Xcode.app" }
if !left.isEmpty { print("still Xcode: \(left)"); failed = true }
exit(failed ? 1 : 0)
