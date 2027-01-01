import Foundation

public struct ScopePolicy: Codable, Equatable, Sendable {
    public var allowedArchiveIds: Set<String>
    public var allowedContacts: Set<String> // empty means all within archive unless denied
    public var deniedContacts: Set<String>
    public var maxWindowDays: Int
    public var requireRedaction: Bool

    public init(
        allowedArchiveIds: Set<String> = [],
        allowedContacts: Set<String> = [],
        deniedContacts: Set<String> = [],
        maxWindowDays: Int = 90,
        requireRedaction: Bool = true
    ) {
        self.allowedArchiveIds = allowedArchiveIds
        self.allowedContacts = allowedContacts
        self.deniedContacts = deniedContacts
        self.maxWindowDays = maxWindowDays
        self.requireRedaction = requireRedaction
    }
}

public struct GateRequest: Identifiable, Equatable, Sendable {
    public let id: String
    public let callerName: String
    public let toolName: String
    public let querySummary: String
    public let requestedArchiveId: String
    public let requestedContact: String?
    public let requestedWindowDays: Int
    public let requestsUnredacted: Bool
    public let timestamp: Date

    public init(
        id: String = UUID().uuidString,
        callerName: String,
        toolName: String,
        querySummary: String,
        requestedArchiveId: String,
        requestedContact: String? = nil,
        requestedWindowDays: Int = 30,
        requestsUnredacted: Bool = false,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.callerName = callerName
        self.toolName = toolName
        self.querySummary = querySummary
        self.requestedArchiveId = requestedArchiveId
        self.requestedContact = requestedContact
        self.requestedWindowDays = requestedWindowDays
        self.requestsUnredacted = requestsUnredacted
        self.timestamp = timestamp
    }
}

public enum GateDecision: String, Codable, Equatable, Sendable {
    case autoAllowed = "auto_allowed"
    case needsApproval = "needs_approval"
    case approvedOnce = "approved_once"
    case deniedByUser = "denied_by_user"
    case blockedCircuitBreaker = "blocked_circuit_breaker"
    case blockedDeniedContact = "blocked_denied_contact"
}

public struct GateAuditEntry: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let timestamp: String
    public let callerName: String
    public let toolName: String
    public let querySummary: String
    public let hitCount: Int
    public let redactedCount: Int
    public let decision: GateDecision
}

/// Extension point ready to bridge approvals to an external companion app (e.g., mobile push approval).
public protocol ExternalApprovalDelegate: AnyObject, Sendable {
    func requestApproval(for request: GateRequest, reason: String) async -> Bool
}

/// MacGate-inspired local AI Privacy Firewall & Circuit Breaker for MCP 2.0.
public final class MCPApprovalGate: @unchecked Sendable {
    private let lock = NSLock()
    public var policy: ScopePolicy
    public private(set) var circuitBreakerTripped: Bool = false
    public private(set) var auditLog: [GateAuditEntry] = []
    public weak var externalDelegate: ExternalApprovalDelegate?

    public init(policy: ScopePolicy = ScopePolicy()) {
        self.policy = policy
    }

    public func tripCircuitBreaker() {
        lock.lock()
        circuitBreakerTripped = true
        auditLog.insert(GateAuditEntry(
            id: UUID().uuidString,
            timestamp: ISO8601DateFormatter().string(from: Date()),
            callerName: "system",
            toolName: "kill_switch",
            querySummary: "状态栏一键熔断已开启",
            hitCount: 0,
            redactedCount: 0,
            decision: .blockedCircuitBreaker
        ), at: 0)
        lock.unlock()
    }

    public func resetCircuitBreaker() {
        lock.lock()
        circuitBreakerTripped = false
        lock.unlock()
    }

    public func evaluate(_ req: GateRequest) -> (decision: GateDecision, reason: String) {
        lock.lock(); defer { lock.unlock() }
        if circuitBreakerTripped {
            return (.blockedCircuitBreaker, "AI 熔断开关已开启，已拒绝所有请求。")
        }
        if let contact = req.requestedContact, policy.deniedContacts.contains(contact) {
            return (.blockedDeniedContact, "该联系人位于屏蔽名单中。")
        }
        if req.requestsUnredacted && policy.requireRedaction {
            return (.needsApproval, "请求降低敏感信息脱敏级别")
        }
        if !policy.allowedArchiveIds.isEmpty && !policy.allowedArchiveIds.contains(req.requestedArchiveId) {
            return (.needsApproval, "访问范围超出允许的数据源白名单")
        }
        if let contact = req.requestedContact, !policy.allowedContacts.isEmpty && !policy.allowedContacts.contains(contact) {
            return (.needsApproval, "访问对象不在允许的联系人白名单内")
        }
        if req.requestedWindowDays > policy.maxWindowDays {
            return (.needsApproval, "请求时间窗（\(req.requestedWindowDays) 天）超过默认上限（\(policy.maxWindowDays) 天）")
        }
        return (.autoAllowed, "白名单内已脱敏请求")
    }

    public func recordAudit(request: GateRequest, decision: GateDecision, hitCount: Int = 0, redactedCount: Int = 0) {
        lock.lock()
        auditLog.insert(GateAuditEntry(
            id: UUID().uuidString,
            timestamp: ISO8601DateFormatter().string(from: Date()),
            callerName: request.callerName,
            toolName: request.toolName,
            querySummary: String(request.querySummary.prefix(120)),
            hitCount: hitCount,
            redactedCount: redactedCount,
            decision: decision
        ), at: 0)
        if auditLog.count > 200 { auditLog.removeLast() }
        lock.unlock()
    }
}
