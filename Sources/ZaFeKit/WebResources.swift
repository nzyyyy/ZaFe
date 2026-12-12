import Foundation

/// 定位产品网页资源与仅用于验收的设计稿原稿。
///
/// 生产环境使用 `ZaFe.app/Contents/Resources/web`；开发与测试回退到仓库内的 `web/`。
/// 设计稿原稿只存在于仓库，不进入应用包。
enum WebResources {
    static let productDirectoryName = "web"
    static let indexName = "index.html"
    static let referenceName = "ZaFe-交互设计稿.html"
    static let referenceSHA256 = "b62b6897ec4bab27902cfb01702674f413d2e3333c010ab9b7295e8b2880b2d4"

    static var productDirectory: URL {
        if let bundled = Bundle.main.resourceURL?
            .appendingPathComponent(productDirectoryName, isDirectory: true),
           FileManager.default.fileExists(atPath: bundled.appendingPathComponent(indexName).path) {
            return bundled
        }
        if let override = ProcessInfo.processInfo.environment["ZAFE_WEB_ROOT"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return repositoryRoot.appendingPathComponent(productDirectoryName, isDirectory: true)
    }

    static var productIndex: URL {
        productDirectory.appendingPathComponent(indexName)
    }

    static var referenceDocument: URL {
        if let override = ProcessInfo.processInfo.environment["ZAFE_DESIGN_REFERENCE"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return repositoryRoot.appendingPathComponent(referenceName)
    }

    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
