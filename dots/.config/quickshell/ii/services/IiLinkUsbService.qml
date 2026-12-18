pragma Singleton
pragma ComponentBehavior: Bound

import qs.modules.common
import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Watches USB ADB devices for ii-tools so webcam, mic, screen mirroring,
 * and file transfers can prefer low-jitter `adb reverse` tunnels when cabled.
 */
Singleton {
    id: root

    property bool loaded: false
    property bool adbAvailable: false
    property bool udevAvailable: false
    // Mirror can use any ADB transport. Keep reverse tunnels USB-only.
    property var adbDevices: []
    readonly property var usbDevices: adbDevices.filter(device => !device.wireless)
    property bool refreshing: false

    readonly property bool enabled: (Config.options?.iiTools?.enable ?? false) && (Config.options?.iiTools?.usb ?? true)
    readonly property bool watchActive: loaded && enabled && adbAvailable && udevAvailable && IiLinkService.wantsDaemon
    readonly property int authorizedCount: usbDevices.filter(d => d.status === "device").length

    signal devicesUpdated()

    function load() {
        if (loaded) return;
        loaded = true;
        probeProc.running = true;
    }

    function refreshDevices() {
        if (!adbAvailable) {
            adbDevices = [];
            devicesUpdated();
            return;
        }
        if (adbDevicesProc.running) {
            pendingRefresh = true;
            return;
        }
        refreshing = true;
        adbDevicesProc.running = true;
    }

    property bool pendingRefresh: false

    function _norm(s) {
        return String(s ?? "").toLowerCase().replace(/[^a-z0-9]/g, "");
    }

    /**
     * Find the ADB USB device entry matching a paired phone's model/name.
     * Falls back to a single plugged-in authorized ADB device when unambiguous.
     */
    function findUsbDevice(modelName, devName) {
        const needleModel = _norm(modelName);
        const needleName = _norm(devName);
        let best = null;
        for (let i = 0; i < usbDevices.length; ++i) {
            const d = usbDevices[i];
            const dm = _norm(d.model);
            const matches = dm.length > 0 && (
                (needleModel.length > 0 && (dm === needleModel || dm.includes(needleModel) || needleModel.includes(dm))) ||
                (needleName.length > 0 && (dm.includes(needleName) || needleName.includes(dm)))
            );
            if (matches) {
                if (d.status === "device") return d;
                best = d;
            }
        }
        if (best) return best;
        const authorized = usbDevices.filter(d => d.status === "device");
        if (authorized.length === 1) return authorized[0];
        return null;
    }

    function hasUsbFor(modelName, devName) {
        const d = findUsbDevice(modelName, devName);
        return d !== null && d.status === "device";
    }

    property var _reverseQueue: []
    property var _activeReverse: null

    function forwardReverse(serial, remotePort, localPort, callback) {
        if (!adbAvailable || !serial) {
            if (callback) callback(false, adbAvailable ? "usb" : "adb");
            return;
        }
        _reverseQueue.push({ serial, remotePort, localPort, callback });
        _drainReverseQueue();
    }

    function removeReverse(serial, port) {
        if (!adbAvailable || !serial || !port) return;
        Quickshell.execDetached(["adb", "-s", serial, "reverse", "--remove", `tcp:${port}`]);
    }

    function _drainReverseQueue() {
        if (adbReverseProc.running || _reverseQueue.length === 0) return;
        _activeReverse = _reverseQueue.shift();
        adbReverseProc.command = [
            "adb", "-s", _activeReverse.serial,
            "reverse", `tcp:${_activeReverse.remotePort}`, `tcp:${_activeReverse.localPort}`
        ];
        adbReverseProc.running = true;
    }

    function _parseAdbLine(line) {
        const trimmed = line.trim();
        if (!trimmed || trimmed.startsWith("List of devices") || trimmed.startsWith("*")) return null;
        const m = /^(\S+)\s+(device|unauthorized|offline|recovery|sideload)(?:\s+(.*))?$/.exec(trimmed);
        if (!m) return null;
        const serial = m[1];
        const status = m[2];
        const rest = m[3] ?? "";
        const modelMatch = /\bmodel:(\S+)/.exec(rest);
        const tidMatch = /\btransport_id:(\S+)/.exec(rest);
        return {
            serial: serial,
            wireless: serial.includes(":") || serial.includes("._adb-tls-connect._tcp"),
            status: status,
            model: modelMatch ? modelMatch[1].replace(/_/g, " ") : "",
            transportId: tidMatch ? tidMatch[1] : ""
        };
    }

    Timer {
        id: usbDebounceTimer
        interval: 600
        repeat: false
        onTriggered: root.refreshDevices()
    }

    Process {
        id: probeProc
        command: ["sh", "-c", "command -v adb >/dev/null 2>&1 && echo adb=1 || echo adb=0; command -v udevadm >/dev/null 2>&1 && echo udev=1 || echo udev=0"]
        stdout: StdioCollector {
            onStreamFinished: {
                root.adbAvailable = text.includes("adb=1");
                root.udevAvailable = text.includes("udev=1");
                if (root.adbAvailable) root.refreshDevices();
            }
        }
    }

    Process {
        id: adbDevicesProc
        command: ["adb", "devices", "-l"]
        stdout: StdioCollector {
            onStreamFinished: {
                const parsed = [];
                const lines = text.split("\n");
                for (let i = 0; i < lines.length; ++i) {
                    const entry = root._parseAdbLine(lines[i]);
                    if (entry) parsed.push(entry);
                }
                root.adbDevices = parsed;
                root.refreshing = false;
                root.devicesUpdated();
                if (root.pendingRefresh) {
                    root.pendingRefresh = false;
                    root.refreshDevices();
                }
            }
        }
        onExited: (exitCode, exitStatus) => {
            if (root.refreshing) {
                root.refreshing = false;
                root.adbDevices = [];
                root.devicesUpdated();
            }
        }
    }

    Process {
        id: adbReverseProc
        property string errOut: ""
        stderr: StdioCollector {
            onStreamFinished: adbReverseProc.errOut = text.trim()
        }
        onExited: (exitCode, exitStatus) => {
            const job = root._activeReverse;
            root._activeReverse = null;
            if (job && job.callback) {
                let code = "";
                if (exitCode !== 0) {
                    code = adbReverseProc.errOut.toLowerCase().includes("unauthorized") ? "unauthorized" : "usb";
                }
                job.callback(exitCode === 0, code);
            }
            adbReverseProc.errOut = "";
            root._drainReverseQueue();
        }
    }

    Process {
        id: udevProc
        running: root.watchActive
        command: ["udevadm", "monitor", "--udev", "--subsystem-match=usb"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: _ => usbDebounceTimer.restart()
        }
    }

    Connections {
        target: IiLinkService
        function onConnectedDevicesChanged() {
            if (root.enabled && root.adbAvailable) usbDebounceTimer.restart();
        }
    }
}
