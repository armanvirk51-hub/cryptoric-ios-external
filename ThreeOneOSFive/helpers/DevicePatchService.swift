import Foundation

enum DevicePatchService {
    static func applyNormalAvatarPatch(_ patch: NormalAvatarPatch) throws -> PatchTransactionReceipt {
        // Restore any other active FF Normal avatar patch first so the original
        // game file backup is never overwritten by a previously applied mod.
        for other in NormalAvatarPatch.allCases where other != patch {
            if latestReceipt(projectID: other.projectID) != nil {
                try restoreAll(projectID: other.projectID)
            }
        }

        guard let containerPath = ContainerStore.resolveAppContainerPath(bundleID: NormalAvatarPatch.targetBundleID) else {
            throw PatchPackageError.targetAppUnavailable(NormalAvatarPatch.targetBundleID)
        }
        let grantHandle = ContainerStore.grantContainerAccess(containerPath)
        let project = patch.makeProject(containerPath: containerPath)
        if grantHandle >= 0 {
            bad_query_release(grantHandle)
        }
        return try apply(project: project, targetBundleID: NormalAvatarPatch.targetBundleID)
    }

    static func restoreNormalAvatarToOriginal() throws {
        let originalData = NormalAvatarPatch.originalPayloadData
        guard !originalData.isEmpty else {
            throw PatchPackageError.restoreFailed
        }

        try withResolvedContainers(bundleIDs: [NormalAvatarPatch.targetBundleID]) { roots in
            guard let root = roots[NormalAvatarPatch.targetBundleID] else {
                throw PatchPackageError.targetAppUnavailable(NormalAvatarPatch.targetBundleID)
            }
            let relativePath = NormalAvatarPatch.resolveTargetRelativePath(in: root.path)
            let targetURL = try PatchPathValidator.resolveContainedTargetURL(
                relativePath: relativePath,
                containerRoot: root
            )
            let parentDir = targetURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: parentDir.path) {
                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            }
            try originalData.write(to: targetURL, options: [.atomic])
        }

        if let backupRoot = try? PatchProjectLibrary.backupRootURL() {
            for patch in NormalAvatarPatch.allCases {
                let projectDir = backupRoot.appendingPathComponent(patch.projectID.uuidString, isDirectory: true)
                if FileManager.default.fileExists(atPath: projectDir.path) {
                    try? FileManager.default.removeItem(at: projectDir)
                }
            }
        }
    }

    static func applyFFMaxAvatarPatch(_ patch: FFMaxAvatarPatch) throws -> PatchTransactionReceipt {
        // Restore any other active FF MAX avatar patch first so the original
        // game file backup is never overwritten by a previously applied mod.
        for other in FFMaxAvatarPatch.allCases where other != patch {
            if latestReceipt(projectID: other.projectID) != nil {
                try restoreAll(projectID: other.projectID)
            }
        }

        guard let containerPath = ContainerStore.resolveAppContainerPath(bundleID: FFMaxAvatarPatch.targetBundleID) else {
            throw PatchPackageError.targetAppUnavailable(FFMaxAvatarPatch.targetBundleID)
        }
        let grantHandle = ContainerStore.grantContainerAccess(containerPath)
        let project = patch.makeProject(containerPath: containerPath)
        if grantHandle >= 0 {
            bad_query_release(grantHandle)
        }
        return try apply(project: project, targetBundleID: FFMaxAvatarPatch.targetBundleID)
    }

    static func applyRemotePatch(_ remote: RemotePatchEntry, payloadData: Data) throws -> PatchTransactionReceipt {
        if remote.gameMode == "normal" {
            for other in NormalAvatarPatch.allCases {
                if latestReceipt(projectID: other.projectID) != nil {
                    try restoreAll(projectID: other.projectID)
                }
            }
        } else if remote.gameMode == "max" {
            for other in FFMaxAvatarPatch.allCases {
                if latestReceipt(projectID: other.projectID) != nil {
                    try restoreAll(projectID: other.projectID)
                }
            }
        }

        let targetBundle = remote.targetBundleID
        if let magic = "3105PATCH\0".data(using: .utf8), payloadData.starts(with: magic) {
            let decoded = try PatchPackageCodec.decode(payloadData, password: nil)
            var project = decoded.project
            project.id = remote.projectID
            return try apply(project: project, targetBundleID: targetBundle)
        }

        guard let containerPath = ContainerStore.resolveAppContainerPath(bundleID: targetBundle) else {
            throw PatchPackageError.targetAppUnavailable(targetBundle)
        }
        let grantHandle = ContainerStore.grantContainerAccess(containerPath)
        defer {
            if grantHandle >= 0 { bad_query_release(grantHandle) }
        }
        let rule = PatchRule(
            id: remote.ruleID,
            bundleID: targetBundle,
            relativePath: remote.targetRelativePath,
            replacementFilename: remote.targetFilename,
            replacementData: payloadData
        )
        let project = PatchProject(
            id: remote.projectID,
            name: remote.title,
            bundleIdentifiers: [targetBundle],
            directories: [],
            rules: [rule]
        )
        return try apply(project: project, targetBundleID: targetBundle)
    }

    static func apply(project: PatchProject, targetBundleID: String? = nil) throws -> PatchTransactionReceipt {
        let activeProject = targetBundleID != nil ? remapProject(project, to: targetBundleID!) : project
        let bundleIDs = orderedBundleIdentifiers(in: activeProject)
        return try withResolvedContainers(bundleIDs: bundleIDs) { roots in
            try PatchTransaction.apply(
                project: activeProject,
                backupRoot: try PatchProjectLibrary.backupRootURL(),
                containerResolver: { bundleID in
                    guard let root = roots[bundleID] else {
                        throw PatchPackageError.targetAppUnavailable(bundleID)
                    }
                    return root
                }
            )
        }
    }

    private static func remapProject(_ project: PatchProject, to targetBundleID: String) -> PatchProject {
        let isSourceSame = project.allBundleIdentifiers.allSatisfy { $0.caseInsensitiveCompare(targetBundleID) == .orderedSame }
        if isSourceSame && !project.rules.isEmpty && project.rules.allSatisfy({ $0.bundleID.caseInsensitiveCompare(targetBundleID) == .orderedSame }) {
            return project
        }

        let newRules = project.rules.map { rule -> PatchRule in
            var r = rule
            let oldBundle = r.bundleID
            if oldBundle.caseInsensitiveCompare(targetBundleID) != .orderedSame {
                r.bundleID = targetBundleID
                if r.relativePath.contains("\(oldBundle).plist") {
                    r.relativePath = r.relativePath.replacingOccurrences(of: "\(oldBundle).plist", with: "\(targetBundleID).plist")
                }
            }
            return r
        }

        let newDirectories = project.directories.map { dir -> PatchDirectory in
            var d = dir
            if d.bundleID.caseInsensitiveCompare(targetBundleID) != .orderedSame {
                d.bundleID = targetBundleID
            }
            return d
        }

        return PatchProject(
            id: project.id,
            name: project.name,
            createdAt: project.createdAt,
            updatedAt: project.updatedAt,
            bundleIdentifiers: [targetBundleID],
            directories: newDirectories,
            rules: newRules
        )
    }

    static func restore(receipt: PatchTransactionReceipt) throws {
        let bundleIDs = try PatchTransaction.requiredBundleIdentifiers(for: receipt)
        try withResolvedContainers(bundleIDs: bundleIDs) { roots in
            try PatchTransaction.restore(
                receipt: receipt,
                containerResolver: { bundleID in
                    guard let root = roots[bundleID] else {
                        throw PatchPackageError.targetAppUnavailable(bundleID)
                    }
                    return root
                }
            )
        }
    }

    static func latestReceipt(projectID: UUID) -> PatchTransactionReceipt? {
        guard let backupRoot = try? PatchProjectLibrary.backupRootURL() else { return nil }
        return PatchTransaction.latestReceipt(projectID: projectID, backupRoot: backupRoot)
    }

    static func allAppliedReceipts(projectID: UUID) -> [PatchTransactionReceipt] {
        guard let backupRoot = try? PatchProjectLibrary.backupRootURL() else { return [] }
        return PatchTransaction.allAppliedReceipts(projectID: projectID, backupRoot: backupRoot)
    }

    static func restoreAll(projectID: UUID) throws {
        let receipts = allAppliedReceipts(projectID: projectID)
        var failures = 0
        for receipt in receipts {
            do {
                try restore(receipt: receipt)
            } catch {
                failures += 1
            }
        }
        guard failures == 0 else {
            throw PatchPackageError.restoreFailed
        }
        // Only delete the backups after every receipt restored with verification.
        // Deleting them on partial failure would permanently strand patched files.
        if !receipts.isEmpty {
            guard let backupRoot = try? PatchProjectLibrary.backupRootURL() else {
                throw PatchPackageError.restoreFailed
            }
            let projectDir = backupRoot.appendingPathComponent(projectID.uuidString, isDirectory: true)
            try FileManager.default.removeItem(at: projectDir)
        }
    }

    private static func orderedBundleIdentifiers(in project: PatchProject) -> [String] {
        project.allBundleIdentifiers
    }

    private static func withResolvedContainers<T>(
        bundleIDs: [String],
        operation: ([String: URL]) throws -> T
    ) throws -> T {
        var roots: [String: URL] = [:]
        var grantHandles: [Int64] = []
        defer {
            for handle in grantHandles where handle >= 0 {
                bad_query_release(handle)
            }
        }

        for bundleID in bundleIDs {
            guard let path = ContainerStore.resolveAppContainerPath(bundleID: bundleID) else {
                throw PatchPackageError.targetAppUnavailable(bundleID)
            }
            // Accept the path as long as it looks like a UUID container directory —
            // this covers /var/mobile/Containers/Data/Application (iOS 15–18),
            // /var/containers/Data/Application (iOS 26+), and /private/var/... variants.
            let lc = path.lowercased()
            let isValidContainer = ContainerStore.isApplicationContainerPath(path)
                || lc.contains("/containers/data/application/")
                || lc.contains("/data/application/")
            guard isValidContainer else {
                throw PatchPackageError.targetAppUnavailable(bundleID)
            }
            let handle = ContainerStore.grantContainerAccess(path)
            if handle >= 0 {
                grantHandles.append(handle)
            }
            roots[bundleID] = PatchPathValidator.canonicalFileURL(URL(fileURLWithPath: path, isDirectory: true))
        }
        return try operation(roots)
    }
}
