import Foundation

// Completed, finite work stages, not elapsed time or an estimate of bytes.
public struct LocalProfileImportProgress {
    public enum Stage: CaseIterable, Hashable { case resolve, details, avatar, gifts, collections, assets, publications, save }
    private let stages: Set<Stage>
    private var done = Set<Stage>()
    public init(includePublications: Bool) {
        stages = Set(Stage.allCases.filter { includePublications || $0 != .publications })
    }
    public mutating func complete(_ stage: Stage) { if stages.contains(stage) { done.insert(stage) } }
    public var percent: Int { done.count * 100 / stages.count }
}
