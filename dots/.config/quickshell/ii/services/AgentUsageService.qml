pragma Singleton
pragma ComponentBehavior: Bound

import Quickshell
import Quickshell.Io
import QtCore
import QtQuick
import qs.modules.common
import qs.modules.common.functions

Singleton {
    id: root

    property bool refreshing: false
    property string lastUpdated: ""

    // Claude Code
    property bool claudeAvailable: false
    property bool claudeSignedIn: false
    property string claudeUser: ""
    property string claudeTier: ""
    property int claudeSessionPercent: 0
    property int claudeWeeklyPercent: 0
    property string claudeWeeklyReset: ""
    property string claudeSessionReset: ""

    // Antigravity
    property bool antigravityAvailable: false
    property bool antigravitySignedIn: false
    property string antigravityUser: ""
    property string antigravityTier: ""
    property real antigravityGeminiWeeklyRemaining: 1.0
    property string antigravityGeminiWeeklyReset: ""
    property real antigravityGemini5hRemaining: 1.0
    property string antigravityGemini5hReset: ""
    property real antigravity3pWeeklyRemaining: 1.0
    property string antigravity3pWeeklyReset: ""
    property real antigravity3p5hRemaining: 1.0
    property string antigravity3p5hReset: ""
    property bool _agyTokenFileMissing: false
    property bool _agyTierCacheMissing: false
    property bool _agyKeyringSignedIn: false
    property bool _agyAuthRejected: false
    property bool _agyWatchReloadPending: false

    // Codex
    property bool codexAvailable: false
    property bool codexSignedIn: false
    property string codexUser: ""
    property string codexPlanType: ""
    property real codexPrimaryRemaining: 1.0
    property int codexPrimaryPercent: 0
    property string codexPrimaryReset: ""
    property real codexPrimaryWindowHours: 720
    property string codexPrimaryLabel: "30d:"
    property real codexSecondaryRemaining: 1.0
    property int codexSecondaryPercent: 0
    property string codexSecondaryReset: ""
    property real codexSecondaryWindowHours: 168
    property string codexSecondaryLabel: "Wk:"
    property bool codexHasSecondary: false

    readonly property bool anyAvailable: claudeAvailable || antigravityAvailable || codexAvailable

    readonly property string summarySubtitle: {
        let signed = []
        if (claudeAvailable && claudeSignedIn) signed.push("Claude Code")
        if (antigravityAvailable && antigravitySignedIn) signed.push("Antigravity")
        if (codexAvailable && codexSignedIn) signed.push("Codex")
        if (signed.length === 0) {
            let available = []
            if (claudeAvailable) available.push("Claude")
            if (antigravityAvailable) available.push("Antigravity")
            if (codexAvailable) available.push("Codex")
            if (available.length > 0) return Translation.tr("Signed out")
            return Translation.tr("No agents installed")
        }
        return signed.join(" & ")
    }

    readonly property string summaryText: {
        let parts = []
        if (claudeAvailable && claudeSignedIn) {
            parts.push(`Claude: ${claudeWeeklyPercent}% used`)
        }
        if (antigravityAvailable && antigravitySignedIn) {
            const geminiPct = Math.round(antigravityGeminiWeeklyRemaining * 100)
            parts.push(`Gemini: ${geminiPct}% left`)
        }
        if (codexAvailable && codexSignedIn) {
            const codexPct = Math.round(codexPrimaryRemaining * 100)
            parts.push(`Codex: ${codexPct}% left`)
        }
        if (parts.length === 0) {
            if (claudeAvailable || antigravityAvailable || codexAvailable) {
                return Translation.tr("Agents signed out")
            }
            return Translation.tr("No agents installed")
        }
        return parts.join("  •  ")
    }

    function formatResetTime(isoStr, nowRef) {
        if (!isoStr || isoStr.length === 0) return ""
        try {
            const d = new Date(isoStr)
            if (isNaN(d.getTime())) return isoStr
            const now = (nowRef instanceof Date) ? nowRef : (DateTime?.clock?.date ?? new Date())
            const diffMs = d.getTime() - now.getTime()
            if (diffMs <= 0) return Translation.tr("Resetting soon")
            const diffHours = Math.floor(diffMs / (1000 * 60 * 60))
            const diffMinutes = Math.floor((diffMs % (1000 * 60 * 60)) / (1000 * 60))
            let rel = ""
            if (diffHours >= 24) {
                const days = Math.floor(diffHours / 24)
                const remHours = diffHours % 24
                rel = `${days}d ${remHours}h`
            } else if (diffHours > 0) {
                rel = `${diffHours}h ${diffMinutes}m`
            } else if (diffMinutes > 0) {
                rel = `${diffMinutes}m`
            } else {
                rel = "< 1m"
            }
            const timeStr = d.toLocaleDateString(undefined, { month: "short", day: "numeric" }) + ", " +
                            d.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" })
            return `${timeStr} (in ${rel})`
        } catch (e) {
            return isoStr
        }
    }

    // Parses Claude CLI reset strings like "Dec 4, 7:40pm (America/New_York)" or
    // "Dec 5, 12pm (America/New_York)" into an ISO timestamp string.
    // Returns "" if the string can't be parsed.
    function parseCliResetToIso(resetStr) {
        if (!resetStr || resetStr.length === 0) return ""
        try {
            // Strip trailing timezone parenthetical
            const stripped = resetStr.replace(/\s*\([^)]*\)\s*$/, "").trim()
            // Match "Mon D, H[:MM]am/pm"
            const m = stripped.match(/^([A-Za-z]{3})\s+(\d{1,2}),\s*(\d{1,2})(?::(\d{2}))?\s*(am|pm)$/i)
            if (!m) return ""
            const monthNames = ["jan", "feb", "mar", "apr", "may", "jun",
                                "jul", "aug", "sep", "oct", "nov", "dec"]
            const month = monthNames.indexOf(m[1].toLowerCase())
            if (month < 0) return ""
            const day = parseInt(m[2], 10)
            let hours = parseInt(m[3], 10) % 12
            if (m[5].toLowerCase() === "pm") hours += 12
            const minutes = m[4] ? parseInt(m[4], 10) : 0
            const now = DateTime?.clock?.date ?? new Date()
            // Use the current year; if the result lands in the future by more than
            // a week, the reset likely belongs to the previous year (year rollover).
            let year = now.getFullYear()
            let d = new Date(year, month, day, hours, minutes, 0, 0)
            if (d.getTime() - now.getTime() > 7 * 24 * 3600 * 1000) {
                year -= 1
                d = new Date(year, month, day, hours, minutes, 0, 0)
            }
            return d.toISOString()
        } catch (e) {
            return ""
        }
    }

    function load() {
        loadCached()
        refresh()
    }

    function loadCached() {
        loadClaudeJson()
        loadAgyJson()
        loadCodexJson()
    }

    function loadClaudeJson() {
        try {
            const raw = claudeConfigFileView.text()
            if (!raw || raw.length === 0) {
                root.claudeUser = ""
                root.claudeTier = ""
                root.claudeSignedIn = false
                return
            }
            const parsed = JSON.parse(raw)
            if (parsed.oauthAccount && (parsed.oauthAccount.emailAddress || parsed.oauthAccount.displayName)) {
                root.claudeUser = parsed.oauthAccount.emailAddress || parsed.oauthAccount.displayName || ""
                const orgType = parsed.oauthAccount.organizationType ?? ""
                const billingType = parsed.oauthAccount.billingType ?? ""
                const hasActiveSub = billingType !== "" && billingType !== "none"
                if (hasActiveSub && orgType === "claude_pro") {
                    root.claudeTier = "Pro"
                } else if (hasActiveSub && orgType.length > 0) {
                    root.claudeTier = orgType
                } else {
                    root.claudeTier = "Free"
                }
                root.claudeSignedIn = true
            } else {
                root.claudeUser = ""
                root.claudeTier = ""
                root.claudeSignedIn = false
                root.claudeSessionPercent = 0
                root.claudeWeeklyPercent = 0
                root.claudeSessionReset = ""
                root.claudeWeeklyReset = ""
            }
            if (parsed.cachedUsageUtilization && parsed.cachedUsageUtilization.utilization && root.claudeSignedIn) {
                const u = parsed.cachedUsageUtilization.utilization
                if (u.five_hour && typeof u.five_hour.utilization === "number") {
                    root.claudeSessionPercent = Math.round(u.five_hour.utilization)
                    if (u.five_hour.resets_at) {
                        root.claudeSessionReset = u.five_hour.resets_at
                    }
                }
                if (u.seven_day && typeof u.seven_day.utilization === "number") {
                    root.claudeWeeklyPercent = Math.round(u.seven_day.utilization)
                    if (u.seven_day.resets_at) {
                        root.claudeWeeklyReset = u.seven_day.resets_at
                    }
                }
            }
        } catch (e) {
            console.error("[AgentUsageService] Error reading cached .claude.json:", e)
        }
    }

    function clearAntigravityState() {
        root.antigravitySignedIn = false
        root.antigravityUser = ""
        root.antigravityTier = ""
        root.antigravityGeminiWeeklyRemaining = 1.0
        root.antigravityGeminiWeeklyReset = ""
        root.antigravityGemini5hRemaining = 1.0
        root.antigravityGemini5hReset = ""
        root.antigravity3pWeeklyRemaining = 1.0
        root.antigravity3pWeeklyReset = ""
        root.antigravity3p5hRemaining = 1.0
        root.antigravity3p5hReset = ""
    }

    function loadAgyJson() {
        if (root._agyAuthRejected) {
            root.clearAntigravityState()
            return
        }

        let hasFileToken = false
        try {
            if (!root._agyTokenFileMissing) {
                const raw = agyAuthFileView.text()
                if (raw && raw.length > 0) {
                    const parsed = JSON.parse(raw)
                    const tok = parsed.token
                    hasFileToken = Boolean((tok && (tok.access_token || tok.refresh_token)) || parsed.access_token || parsed.refresh_token)
                    if (hasFileToken) {
                        root._agyKeyringSignedIn = false
                        root.antigravitySignedIn = true
                        if (parsed.id_token_email) {
                            root.antigravityUser = parsed.id_token_email
                        }
                    }
                }
            }
        } catch (e) {
            console.error("[AgentUsageService] Error reading cached antigravity-oauth-token:", e)
        }

        if (!hasFileToken && !root._agyKeyringSignedIn) {
            root.clearAntigravityState()
            return
        }

        try {
            if (!root._agyTierCacheMissing) {
                const tierRaw = agyTierCacheView.text()
                if (tierRaw && tierRaw.length > 0) {
                    const tierData = JSON.parse(tierRaw)
                    if (tierData.tier && tierData.tier !== "Consumer") {
                        root.antigravityTier = tierData.tier
                    }
                    if (tierData.email && !root.antigravityUser) {
                        root.antigravityUser = tierData.email
                    }
                }
            }
        } catch (e) {}
    }

    function loadCodexJson() {
        try {
            const raw = codexAuthFileView.text()
            if (!raw || raw.length === 0) {
                root.codexSignedIn = false
                return
            }
            const parsed = JSON.parse(raw)
            if (parsed.tokens && (parsed.tokens.access_token || parsed.tokens.id_token)) {
                root.codexSignedIn = true
            } else {
                root.codexSignedIn = false
            }
        } catch (e) {
            console.error("[AgentUsageService] Error reading cached .codex/auth.json:", e)
        }
    }

    function parseProbeOutput(output) {
        if (!output || output.length === 0) return
        const lines = output.split("\n")
        for (let i = 0; i < lines.length; i++) {
            const line = lines[i].trim()
            if (line.indexOf("claude:") === 0) {
                const p = line.substring(7).trim()
                root.claudeAvailable = p.length > 0
            } else if (line.indexOf("agy:") === 0) {
                const p = line.substring(4).trim()
                root.antigravityAvailable = p.length > 0
            } else if (line.indexOf("codex:") === 0) {
                const p = line.substring(6).trim()
                root.codexAvailable = p.length > 0
            }
        }
    }

    function parseClaudeOutput(output) {
        if (!output || output.length === 0) return
        try {
            const data = JSON.parse(output)
            root.claudeAvailable = true

            // When logged out, credential_expires_at is absent and result contains no session/weekly quotas.
            // When logged in via subscription or OAuth, credential_expires_at is present or result contains session/weekly usage.
            const hasSessionUsage = Boolean(data.result) && /Current session:\s*\d+%/i.test(data.result)
            const hasWeeklyUsage = Boolean(data.result) && /Current week.*:\s*\d+%/i.test(data.result)
            const hasCredentials = Boolean(data.credential_expires_at)

            if (!hasCredentials && !hasSessionUsage && !hasWeeklyUsage) {
                root.claudeSignedIn = false
                root.claudeUser = ""
                root.claudeTier = ""
                root.claudeSessionPercent = 0
                root.claudeWeeklyPercent = 0
                root.claudeSessionReset = ""
                root.claudeWeeklyReset = ""
                return
            }

            root.claudeSignedIn = true
            if (data.result) {
                const res = data.result
                const sessionMatch = res.match(/Current session:\s*(\d+)%\s*used(?:\s*·\s*resets\s*([^\n]+))?/i)
                if (sessionMatch) {
                    root.claudeSessionPercent = parseInt(sessionMatch[1])
                    if (sessionMatch[2]) {
                        root.claudeSessionReset = parseCliResetToIso(sessionMatch[2].trim())
                    }
                }
                const weekMatch = res.match(/Current week(?:\s*\([^)]+\))?:\s*(\d+)%\s*used(?:\s*·\s*resets\s*([^\n]+))?/i)
                if (weekMatch) {
                    root.claudeWeeklyPercent = parseInt(weekMatch[1])
                    if (weekMatch[2]) {
                        root.claudeWeeklyReset = parseCliResetToIso(weekMatch[2].trim())
                    }
                }
            }
        } catch (e) {
            console.error("[AgentUsageService] Error parsing claude output:", e)
        }
    }

    function parseAgyUsagePayload(data) {
        if (data && data.status === "SUCCESS" && data.command && data.command.data && data.command.data.groups) {
            root.antigravitySignedIn = true
            const groups = data.command.data.groups
            for (let i = 0; i < groups.length; i++) {
                const grp = groups[i]
                const name = grp.name || ""
                const buckets = grp.buckets || []
                if (name.indexOf("Gemini") !== -1) {
                    for (let j = 0; j < buckets.length; j++) {
                        const b = buckets[j]
                        if (b.window === "weekly" || (b.id && b.id.indexOf("weekly") !== -1)) {
                            root.antigravityGeminiWeeklyRemaining = b.remaining_fraction !== undefined ? b.remaining_fraction : 1.0
                            root.antigravityGeminiWeeklyReset = b.reset_time || ""
                        } else if (b.window === "5h" || (b.id && b.id.indexOf("5h") !== -1)) {
                            root.antigravityGemini5hRemaining = b.remaining_fraction !== undefined ? b.remaining_fraction : 1.0
                            root.antigravityGemini5hReset = b.reset_time || ""
                        }
                    }
                } else if (name.indexOf("Claude") !== -1 || name.indexOf("GPT") !== -1) {
                    for (let j = 0; j < buckets.length; j++) {
                        const b = buckets[j]
                        if (b.window === "weekly" || (b.id && b.id.indexOf("weekly") !== -1)) {
                            root.antigravity3pWeeklyRemaining = b.remaining_fraction !== undefined ? b.remaining_fraction : 1.0
                            root.antigravity3pWeeklyReset = b.reset_time || ""
                        } else if (b.window === "5h" || (b.id && b.id.indexOf("5h") !== -1)) {
                            root.antigravity3p5hRemaining = b.remaining_fraction !== undefined ? b.remaining_fraction : 1.0
                            root.antigravity3p5hReset = b.reset_time || ""
                        }
                    }
                }
            }
        }
    }

    function parseAgyOutput(output) {
        if (!output || output.length === 0) return
        try {
            const data = JSON.parse(output)
            if (data.available !== undefined) {
                root.antigravityAvailable = Boolean(data.available)
                if (!data.signedIn) {
                    root._agyKeyringSignedIn = false
                    root._agyAuthRejected = !root._agyTokenFileMissing && !data.networkError
                    if (!data.networkError) {
                        root.clearAntigravityState()
                    }
                    return
                }
                root._agyAuthRejected = false
                root.antigravitySignedIn = true
                if (root._agyTokenFileMissing) {
                    root._agyKeyringSignedIn = true
                }
                if (data.email) root.antigravityUser = data.email
                if (data.tier) root.antigravityTier = data.tier
                if (data.networkError || !data.usage) return
                parseAgyUsagePayload(data.usage)
                return
            }

            // Fallback for raw `agy -p /usage --output-format json` payload
            root.antigravityAvailable = true
            parseAgyUsagePayload(data)
        } catch (e) {
            console.error("[AgentUsageService] Error parsing agy output:", e)
        }
    }

    function parseCodexOutput(output) {
        if (!output || output.length === 0) return
        try {
            const data = JSON.parse(output)
            root.codexAvailable = data.available ?? true
            if (data.signedIn) {
                root.codexSignedIn = true
                if (data.user) root.codexUser = data.user
                if (data.planType) root.codexPlanType = data.planType

                if (data.primary) {
                    root.codexPrimaryRemaining = data.primary.remainingFraction ?? 1.0
                    root.codexPrimaryPercent = data.primary.usedPercent ?? 0
                    root.codexPrimaryReset = data.primary.resetTime || ""
                    const mins = data.primary.windowDurationMins || 0
                    const hours = mins > 0 ? (mins / 60) : 720
                    root.codexPrimaryWindowHours = hours
                    if (hours >= 720) {
                        root.codexPrimaryLabel = "30d:"
                    } else if (hours >= 168) {
                        root.codexPrimaryLabel = "Wk:"
                    } else {
                        root.codexPrimaryLabel = `${Math.round(hours)}h:`
                    }
                }

                if (data.secondary) {
                    root.codexHasSecondary = true
                    root.codexSecondaryRemaining = data.secondary.remainingFraction ?? 1.0
                    root.codexSecondaryPercent = data.secondary.usedPercent ?? 0
                    root.codexSecondaryReset = data.secondary.resetTime || ""
                    const mins = data.secondary.windowDurationMins || 0
                    const hours = mins > 0 ? (mins / 60) : 168
                    root.codexSecondaryWindowHours = hours
                    if (hours >= 168) {
                        root.codexSecondaryLabel = "Wk:"
                    } else {
                        root.codexSecondaryLabel = `${Math.round(hours)}h:`
                    }
                } else {
                    root.codexHasSecondary = false
                }
            } else {
                root.codexSignedIn = false
            }
        } catch (e) {
            console.error("[AgentUsageService] Error parsing codex output:", e)
        }
    }

    function launchActiveProcs() {
        if (root.claudeAvailable && !claudeProc.running) {
            claudeProc.running = true
        }
        if (root.antigravityAvailable && !agyProc.running) {
            agyProc.running = true
        }
        if (root.codexAvailable && !codexProc.running) {
            codexProc.running = true
        }
        root.checkDone()
    }

    function checkDone() {
        if (!probeProc.running && !claudeProc.running && !agyProc.running && !codexProc.running) {
            root.refreshing = false
            root.lastUpdated = new Date().toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" })
        }
    }

    function refresh() {
        root.refreshing = true
        claudeConfigFileView.reload()
        agyAuthFileView.reload()
        agyTierCacheView.reload()
        codexAuthFileView.reload()
        loadCached()

        if (!probeProc.running) {
            probeProc.running = true
        }
    }

    FileView {
        id: claudeConfigFileView
        path: FileUtils.trimFileProtocol(`${Directories.home}/.claude.json`)
        watchChanges: true
        onFileChanged: {
            this.reload()
            root.loadClaudeJson()
        }
        onLoadedChanged: {
            root.loadClaudeJson()
        }
    }

    FileView {
        id: agyAuthFileView
        path: FileUtils.trimFileProtocol(`${Directories.home}/.gemini/antigravity-cli/antigravity-oauth-token`)
        watchChanges: true
        onFileChanged: {
            root._agyTokenFileMissing = false
            root._agyAuthRejected = false
            root._agyWatchReloadPending = true
            this.reload()
        }
        onLoaded: {
            root._agyTokenFileMissing = false
            const wasSignedIn = root.antigravitySignedIn
            const watchReload = root._agyWatchReloadPending
            root._agyWatchReloadPending = false
            root.loadAgyJson()
            if (watchReload && !wasSignedIn && root.antigravitySignedIn && root.antigravityAvailable && !root.refreshing && !agyProc.running) {
                agyProc.running = true
            }
        }
        onLoadFailed: (error) => {
            root._agyTokenFileMissing = true
            root._agyAuthRejected = false
            root._agyWatchReloadPending = false
            root.loadAgyJson()
        }
    }

    FileView {
        id: agyTierCacheView
        path: FileUtils.trimFileProtocol(`${Directories.home}/.cache/quickshell/antigravity_tier.json`)
        watchChanges: true
        onFileChanged: {
            root._agyTierCacheMissing = false
            this.reload()
        }
        onLoaded: {
            root._agyTierCacheMissing = false
            root.loadAgyJson()
        }
        onLoadFailed: (error) => {
            root._agyTierCacheMissing = true
            root.loadAgyJson()
        }
    }

    FileView {
        id: codexAuthFileView
        path: FileUtils.trimFileProtocol(`${Directories.home}/.codex/auth.json`)
        watchChanges: true
        onFileChanged: {
            this.reload()
            root.loadCodexJson()
        }
        onLoadedChanged: {
            root.loadCodexJson()
        }
    }

    Process {
        id: probeProc
        command: ["bash", "-c", "echo claude:$(command -v claude || (test -x ~/.npm-global/bin/claude && echo ~/.npm-global/bin/claude) || true); echo agy:$(command -v agy || (test -x ~/.local/bin/agy && echo ~/.local/bin/agy) || true); echo codex:$(command -v codex || (test -x ~/.cargo/bin/codex && echo ~/.cargo/bin/codex) || true)"]
        stdout: StdioCollector {
            id: probeCollector
            onStreamFinished: {
                root.parseProbeOutput(probeCollector.text)
                root.launchActiveProcs()
            }
        }
        onExited: (exitCode, exitStatus) => {
            root.launchActiveProcs()
        }
    }

    Process {
        id: claudeProc
        command: ["claude", "-p", "/usage", "--output-format", "json"]
        stdout: StdioCollector {
            id: claudeCollector
            onStreamFinished: {
                root.parseClaudeOutput(claudeCollector.text)
            }
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0) {
                if (exitCode === 127) {
                    root.claudeAvailable = false
                } else {
                    root.loadClaudeJson()
                }
            }
            root.checkDone()
        }
    }

    Process {
        id: agyProc
        command: ["python3", Quickshell.shellPath("scripts/ai/antigravity-usage.py")]
        stdout: StdioCollector {
            id: agyCollector
            onStreamFinished: {
                root.parseAgyOutput(agyCollector.text)
            }
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0) {
                root.loadAgyJson()
            }
            root.checkDone()
        }
    }

    Process {
        id: codexProc
        command: ["python3", Quickshell.shellPath("scripts/ai/codex-usage.py")]
        stdout: StdioCollector {
            id: codexCollector
            onStreamFinished: {
                root.parseCodexOutput(codexCollector.text)
            }
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0) {
                root.loadCodexJson()
            }
            root.checkDone()
        }
    }

    Timer {
        interval: 300000 // 5 minutes
        running: true
        repeat: true
        onTriggered: {
            root.refresh()
        }
    }
}
