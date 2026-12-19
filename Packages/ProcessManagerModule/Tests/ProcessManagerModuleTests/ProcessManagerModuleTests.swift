import Foundation
import Testing
@testable import ProcessManagerModule

@Suite("ProcessManagerModule Tests")
struct ProcessManagerModuleTests {
    @Test("ProcessListParser parses ps output, excludes self PID, and sorts by CPU or Memory")
    func parseAndSortProcesses() {
        let ps = """
          101  12.5 524288 /Applications/Spotify.app/Contents/MacOS/Spotify
          202  85.2  65536 /opt/homebrew/bin/node
          303   0.4 1048576 /Applications/Xcode.app/Contents/MacOS/Xcode
          999   1.0  10240 /Applications/NotchCore.app/Contents/MacOS/NotchCore
        """
        let parsed = ProcessListParser.parse(
            psOutput: ps,
            guiAppPIDs: [101, 303],
            guiAppNames: [101: "Spotify", 303: "Xcode"],
            excludingPID: 999
        )
        #expect(parsed.count == 3)
        #expect(!parsed.contains(where: { $0.pid == 999 }))

        let byCPU = ProcessListParser.sort(parsed, by: .cpu)
        #expect(byCPU.first?.name == "node")
        #expect(byCPU.first?.formattedCPU == "85.2%")

        let byMem = ProcessListParser.sort(parsed, by: .memory)
        #expect(byMem.first?.name == "Xcode")
        #expect(byMem.first?.formattedMemory == "1.0 GB")
    }

    @Test("ProcessManagerModule refuses dangerous PIDs (<= 1 or self)")
    @MainActor
    func refusesDangerousPIDs() {
        let module = ProcessManagerModule()
        #expect(!module.killProcess(RunningProcessItem(pid: 0, name: "group", commandPath: "/bin/sh", cpuPercent: 0, memoryMB: 0, isGUIApp: false)))
        #expect(!module.killProcess(RunningProcessItem(pid: -1, name: "all", commandPath: "/bin/sh", cpuPercent: 0, memoryMB: 0, isGUIApp: false)))
        #expect(!module.killProcess(RunningProcessItem(pid: 1, name: "launchd", commandPath: "/sbin/launchd", cpuPercent: 0, memoryMB: 0, isGUIApp: false)))
        let selfPID = ProcessInfo.processInfo.processIdentifier
        #expect(!module.killProcess(RunningProcessItem(pid: selfPID, name: "self", commandPath: "/self", cpuPercent: 0, memoryMB: 0, isGUIApp: false)))
    }
}
