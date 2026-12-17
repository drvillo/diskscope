import Foundation
import ScanCore

let args = CommandLine.arguments
guard args.count >= 2 else {
  print("ScanBench /absolute/folder|--startup [workers] [--fallback]")
  exit(64)
}
let scan = Scan(
  folder: args[1] == "--startup" ? nil : args[1],
  workers: args.count > 2 ? Int(args[2]) ?? 4 : 4, fallback: args.contains("--fallback"))
let s = scan.wait()
let total = scan.page(scan.root, limit: 0).folder
var usage = rusage()
getrusage(RUSAGE_SELF, &usage)
print(
  "entries=\(s.entries) unique=\(s.uniqueFiles) allocated=\(total.allocated) logical=\(total.logical) errors=\(s.errors) denied=\(s.denied) skipped=\(s.skipped) fallback=\(s.fallback) approximate=\(s.approximate)"
)
print(
  "seconds=\(s.seconds) entries/s=\(Int(Double(s.entries)/s.seconds)) peakRSSBytes=\(usage.ru_maxrss)"
)
exit(s.partial ? 1 : 0)
