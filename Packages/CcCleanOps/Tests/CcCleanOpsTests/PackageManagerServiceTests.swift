import Testing
import Foundation
@testable import CcCleanOps

@Suite("PackageManagerService")
struct PackageManagerServiceTests {

    @Test("Homebrew JSON 解析")
    func parseBrew() {
        let json = """
        {"formulae":[{"name":"python@3.12","versions":{"stable":"3.12.4"}},
                     {"name":"wget","versions":{"stable":"1.24.5"}}]}
        """
        let packages = PackageManagerService.parseBrew(json)
        #expect(packages.count == 2)
        #expect(packages.contains { $0.name == "python@3.12" && $0.version == "3.12.4" })
        #expect(packages.allSatisfy { $0.manager == "homebrew" })
    }

    @Test("pip JSON 解析")
    func parsePip() {
        let json = #"[{"name":"requests","version":"2.32.3"},{"name":"uv","version":"0.5.0"}]"#
        let packages = PackageManagerService.parsePip(json)
        #expect(packages.count == 2)
        #expect(packages.first { $0.name == "uv" }?.version == "0.5.0")
    }

    @Test("yarn NDJSON 解析")
    func parseYarn() {
        let output = """
        {"type":"list","data":{"trees":[{"name":"typescript@5.5.4"}]}}
        {"type":"list","data":{"trees":[{"name":"eslint@9.9.0"}]}}
        """
        let packages = PackageManagerService.parseYarn(output)
        #expect(packages.count == 2)
        #expect(packages.contains { $0.name == "typescript" && $0.version == "5.5.4" })
    }

    @Test("gem 文本解析")
    func parseGem() {
        let output = """
        bundler (2.5.10)
        cocoapods (1.15.2, 1.14.3)
        """
        let packages = PackageManagerService.parseGem(output)
        #expect(packages.count == 2)
        #expect(packages.first { $0.name == "cocoapods" }?.version == "1.15.2")
    }

    @Test("mas 文本解析（名称含空格）")
    func parseMas() {
        let output = """
        497799835 Xcode 15.4
        1333542190 1Password 7 8.10.0
        """
        let packages = PackageManagerService.parseMas(output)
        #expect(packages.count == 2)
        #expect(packages.contains { $0.name == "1Password 7" && $0.version == "8.10.0" })
    }

    @Test("MacPorts 解析")
    func parseMacPorts() {
        let output = """
        python312 @3.12.4+optimizations (active)
        wget @1.24.5 (active)
        """
        let packages = PackageManagerService.parseMacPorts(output)
        #expect(packages.count == 2)
        #expect(packages.first { $0.name == "python312" }?.version == "3.12.4")
    }

    @Test("可执行目录包含常见用户级与版本管理器路径")
    func locatorDirectories() {
        let locator = PackageManagerLocator(
            environment: ["HOME": "/Users/tester", "PATH": "/usr/bin:/bin"],
            extraDirectories: ["/custom/bin"])
        let dirs = locator.searchDirectories
        #expect(dirs.contains("/opt/homebrew/bin"))
        #expect(dirs.contains("/Users/tester/.local/bin"))
        #expect(dirs.contains("/Users/tester/.cargo/bin"))
        #expect(dirs.contains("/custom/bin"))
    }

    @Test("优先级分级正确")
    func priority() {
        #expect(PackageManagerKind.homebrew.priority == 0)
        #expect(PackageManagerKind.pip.priority == 1)
        #expect(PackageManagerKind.macports.priority == 2)
    }
}