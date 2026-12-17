pragma Singleton
pragma ComponentBehavior: Bound

import qs
import qs.services
import qs.modules.common
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Services.Mpris
import Quickshell.Services.Pipewire
import Quickshell.Services.UPower
import QtQuick

/**
 * Lightweight, multi-host ii-tools (`iilink/1`) companion bridge.
 *
 * Design invariants:
 * - Lazy daemon lifecycle: `ii_link` runs ONLY while `peers.json` / `pcs.json` has
 *   paired devices or pairing is open. Zero background process when unused.
 * - Dynamic capability probing: only advertises hardware capabilities whose runtime
 *   tools exist (`pw-cat`, `ffmpeg`, `wf-recorder`, `sshfs`, `adb`, v4l2/gst).
 * - Multi-host ready: per-host keys live in `~/.local/state/quickshell/user/iilink`,
 *   routes include LAN + Tailscale IP/MagicDNS, and `pcLink` / `wakeRelay` enable
 *   PC-to-PC sync and remote Wake-on-LAN across hosts.
 */
Singleton {
    id: root

    // ── Paths & binary discovery ──────────────────────────────────────────────
    function _trimFile(u) {
        return String(u ?? "").replace(/^file:\/\//, "");
    }

    readonly property string stateDir: `${_trimFile(Directories.state)}/user/iilink`
    readonly property string cacheDir: `${_trimFile(Directories.cache)}/iilink`
    readonly property string downloadsDir: _trimFile(Directories.downloads) || `${_trimFile(Directories.home)}/Downloads`
    readonly property string peersJsonPath: `${stateDir}/peers.json`
    readonly property string pcsJsonPath: `${stateDir}/pcs.json`
    readonly property string buildScriptPath: `${_trimFile(Directories.scriptPath)}/iiLink/build-ii-link.sh`

    property bool loaded: false
    property bool peersFileExists: false
    property bool pcsFileExists: false
    property string helperBinPath: ""
    readonly property bool helperInstalled: helperBinPath.length > 0
    property bool buildingHelper: false
    property string buildLog: ""

    property var capsProbe: ({
        pwCat: false,
        ffmpeg: false,
        wfRecorder: false,
        gst: false,
        sshfs: false,
        fusermount3: false,
        wlCopy: false,
        notifySend: false,
        gio: false,
        uinputWritable: false,
        v4l2Devices: []
    })

    // ── Helper process & pairing state ────────────────────────────────────────
    property bool hasPairedPeersOnDisk: false
    property bool hasPairedPcsOnDisk: false
    property bool pairingRequested: false
    property bool pcPairingRequested: false
    property int _restartBackoffMs: 1000

    readonly property var cfg: Config.options?.iiTools ?? ({})
    readonly property bool featureEnabled: cfg.enable ?? true
    readonly property bool wantsDaemon: loaded && featureEnabled && helperInstalled && (
        hasPairedPeersOnDisk ||
        hasPairedPcsOnDisk ||
        pairedPeers.length > 0 ||
        pcPeers.length > 0 ||
        pairingRequested ||
        pcPairingRequested
    )

    property bool helperRunning: helperProc.running
    property bool helperReady: false
    property string lastError: ""

    property string fingerprint: ""
    property string hostName: ""
    property int readyPort: cfg.port ?? 47210
    property var readyAddrs: []
    property var wakeTargets: []
    property bool discoveryOk: false

    property bool pairingActive: false
    property string pairingUrl: ""
    property var pairingQr: []
    property double pairingExpires: 0

    // ── Devices & active selection ────────────────────────────────────────────
    property var pairedPeers: []        // [{ id, name, model, pairedAt, lastSeen }]
    property var connectedDevices: []   // [{ id, name, model, addr, caps, quiet, battery, signal, ringing, cameraStatus, micStatus, phonePerf }]
    property string activeDeviceId: ""
    readonly property var activeDevice: connectedDevices.find(d => d.id === activeDeviceId) ?? connectedDevices[0] ?? null
    readonly property bool anyConnected: connectedDevices.length > 0

    // ── Mirrored notifications, calls, stats, files ───────────────────────────
    property var allNotifications: []   // [{ devId, devName, key, pkg, app, title, text, time, actions, avatar }]
    readonly property var notifications: activeDevice
        ? allNotifications.filter(n => n.devId === activeDevice.id)
        : allNotifications
    property var allNotifApps: []       // [{ devId, pkg, name, blocked }]
    readonly property var notifApps: activeDevice
        ? allNotifApps.filter(a => a.devId === activeDevice.id)
        : []
    readonly property int unreadCount: notifications.length

    property string callState: "idle"   // "idle" | "ringing" | "talking"
    property string callName: ""
    property string callDeviceId: ""
    property string callDeviceName: ""

    readonly property var activePhonePerf: activeDevice?.phonePerf ?? null
    property bool phonePerfSubscribed: false

    // Map of devId -> { mountPath, hostPort }
    property var mountedFiles: ({})
    readonly property string activeMountPath: activeDevice ? (mountedFiles[activeDevice.id]?.mountPath ?? "") : ""

    // ── Hardware sub-sessions (Camera / Mic / Second Screen) ──────────────────
    property int _nextSid: 1
    property int _nextFileId: 1
    property string _linkReverseSerial: ""

    property string cameraState: "idle" // "idle"|"starting"|"ready"|"live"|"error"
    property string cameraDevId: ""
    property int cameraSid: 0
    property string cameraDeviceNode: ""
    property string cameraSinkKind: ""
    property string cameraError: ""
    property bool cameraAsking: false
    property string _cameraAdbSerial: ""
    readonly property var activeCameraStatus: activeDevice?.cameraStatus ?? null

    property string micState: "idle"    // "idle"|"starting"|"ready"|"live"|"error"
    property string micDevId: ""
    property int micSid: 0
    property int micRate: 48000
    property string micError: ""
    property bool micAsking: false
    property string _micAdbSerial: ""
    readonly property var activeMicStatus: activeDevice?.micStatus ?? null

    property string screenState: "idle" // "idle"|"starting"|"ready"|"live"|"error"
    property string screenDevId: ""
    property int screenSid: 0
    property string screenMode: "extend"
    property string screenOrient: "landscape"
    property string screenTransport: ""
    property string screenOutput: ""
    property bool screenCreatedHeadless: false
    property int screenWidth: 0
    property int screenHeight: 0
    property int screenBitrateBps: 0
    property int screenFps: 60
    property string screenEncoder: ""
    property string screenError: ""
    property string _screenToken: ""
    property var _screenParams: null
    property int _screenUsbPort: 0
    property string _screenAdbSerial: ""
    property bool screenAudioOn: false

    // ── Multi-host PC link ────────────────────────────────────────────────────
    property var pcPeers: []            // [{ fp, name, hosts, pairedAt, lastSeen }]
    property var pcConnectedIds: []     // [fp]
    property var pcFound: []            // [{ fp, name, port, addr }]
    property bool pcDiscovering: false
    property var pcPairState: ({
        active: false,
        secret: "",
        fp: "",
        port: 0,
        name: "",
        hosts: [],
        error: ""
    })
    property int _nextPcReq: 1

    // ── Internal tracking ─────────────────────────────────────────────────────
    property var _pendingOps: []
    property var _perfSubscribers: ({})     // devId -> true
    property var _pendingShellReqs: ({})    // id -> fn(ok, err)
    property string _lastClipText: ""
    property string _lastRemoteClipText: ""
    property double _lastRemoteClipMs: 0
    property var _lastSentMediaSignature: ""
    readonly property string _observedClipboard: String(Quickshell.clipboardText ?? "")
    readonly property MprisPlayer trackedPcPlayer: _activePcMediaPlayer()

    on_ObservedClipboardChanged: {
        if ((cfg.clipboard?.enable ?? true) && (anyConnected || pcConnectedIds.length > 0)) {
            clipDebounceTimer.restart();
        }
    }

    signal statusMessage(string msg, bool isError)

    // ══════════════════════════════════════════════════════════════════════════
    // Lifecycle & Probing
    // ══════════════════════════════════════════════════════════════════════════

    function load() {
        if (loaded) return;
        loaded = true;
        probeEnvironment();
    }

    function probeEnvironment() {
        if (!envProbeProc.running) envProbeProc.running = true;
    }

    function buildHelper() {
        if (buildingHelper) return;
        buildingHelper = true;
        buildLog = "Starting build...\n";
        buildProc.running = true;
    }

    function _syncDaemon() {
        if (!loaded) return;
        if (wantsDaemon && !helperProc.running && !restartTimer.running) {
            _startHelper();
        } else if (!wantsDaemon && helperProc.running) {
            _stopHelper();
        }
    }

    function _startHelper() {
        if (!helperInstalled || helperProc.running) return;
        helperReady = false;
        lastError = "";
        Quickshell.execDetached(["mkdir", "-p", stateDir]);
        const port = cfg.port ?? 47210;
        helperProc.command = [helperBinPath, "--state-dir", stateDir, "--port", String(port)];
        helperProc.running = true;
    }

    function _stopHelper() {
        restartTimer.stop();
        helperReady = false;
        _pendingOps = [];
        pairingActive = false;
        connectedDevices = [];
        allNotifications = [];
        allNotifApps = [];
        callState = "idle";
        _teardownAllMediaSessions();
        helperProc.running = false;
    }

    function _sendOp(obj) {
        if (!helperProc.running) {
            if (wantsDaemon && !restartTimer.running) _startHelper();
            _pendingOps.push(obj);
            return;
        }
        if (!helperReady && obj.op !== "config") {
            _pendingOps.push(obj);
            return;
        }
        helperProc.write(JSON.stringify(obj) + "\n");
    }

    function sendToPhone(devId, msg) {
        _sendOp({ op: "send", dev: devId || "*", m: msg });
    }

    function _broadcastHello() {
        if (!helperReady) return;
        for (let i = 0; i < connectedDevices.length; ++i) {
            _sendHelloAndTopics(connectedDevices[i].id);
        }
    }

    function _sendConfigOp() {
        if (!helperReady) return;
        _sendOp({
            op: "config",
            media: cfg.media?.enable ?? true,
            touchpad: cfg.touchpad?.enable ?? true,
            present: true,
            pcLink: cfg.pcLink ?? true
        });
    }

    // ══════════════════════════════════════════════════════════════════════════
    // Capabilities, Routes & Initial State Sync
    // ══════════════════════════════════════════════════════════════════════════

    function _buildCaps() {
        const caps = ["quiet", "have", "mirrorRadio", "fileLane"];
        if (cfg.remote?.enable ?? true) {
            caps.push("remote", "workspaces", "display");
            if (cfg.remote?.power) caps.push("power");
            if (cfg.remote?.unlock) caps.push("unlock");
        }
        if (cfg.audio?.enable ?? true) caps.push("audio");
        if (cfg.media?.enable ?? true) caps.push("media");
        if (cfg.pcMedia?.enable ?? true) caps.push("pcMedia");
        if (cfg.touchpad?.enable ?? true) caps.push("touchpad");
        if (cfg.clipboard?.enable ?? true) {
            caps.push("clip");
            if (cfg.clipboard?.history) caps.push("clipHistory");
        }
        if (cfg.share?.enable ?? true) caps.push("share");
        if (cfg.notifications?.enable ?? true) caps.push("notifs", "notifFilter");
        if (cfg.calls?.enable ?? true) caps.push("calls");
        if ((cfg.files?.enable ?? true) && capsProbe.sshfs) caps.push("files");
        if ((cfg.mic?.enable ?? true) && capsProbe.pwCat) caps.push("mic");
        if ((cfg.camera?.enable ?? true) && capsProbe.ffmpeg && ((capsProbe.v4l2Devices?.length ?? 0) > 0 || capsProbe.gst)) {
            caps.push("camera");
        }
        if ((cfg.screen?.enable ?? true) && capsProbe.wfRecorder) {
            caps.push("screen", "screenTools");
            if (cfg.screen?.wireless ?? true) {
                caps.push("screenWifi", "screenUdp");
                if (capsProbe.ffmpeg) caps.push("screenAudio");
            }
        }
        if (cfg.perf?.enable ?? true) caps.push("perf", "phonePerf");
        if (cfg.wakeOnLan ?? true) caps.push("wakeRelay");
        return caps;
    }

    function _buildActions() {
        const actions = [
            { id: "lock", name: "Lock PC", icon: "lock", toggle: true },
            { id: "nightLight", name: "Night Light", icon: "nightlight", toggle: true },
            { id: "micMute", name: "Mute Mic", icon: "mic_off", toggle: true }
        ];
        if (EasyEffects.available) {
            actions.push({ id: "easyEffects", name: "EasyEffects", icon: "graphic_eq", toggle: true });
        }
        return actions;
    }

    function _buildStateOn() {
        const on = [];
        if (GlobalStates.screenLocked) on.push("lock");
        if (Hyprsunset.temperatureActive) on.push("nightLight");
        if (Audio.source?.audio?.muted) on.push("micMute");
        if (EasyEffects.available && EasyEffects.active) on.push("easyEffects");
        return on;
    }

    function _buildRoutes() {
        const routes = [];
        for (let i = 0; i < readyAddrs.length; ++i) {
            routes.push({ kind: "lan", addr: readyAddrs[i] });
        }
        if ((cfg.awayFromHome ?? true) && TailscaleService.connected && TailscaleService.selfNode?.ip) {
            const route = { kind: "tailscale", addr: TailscaleService.selfNode.ip };
            if (TailscaleService.selfNode.dnsName) route.dns = TailscaleService.selfNode.dnsName;
            routes.push(route);
        }
        return routes;
    }

    function _buildPcLinksPayload() {
        return pcPeers.map(p => ({
            fp: p.fp,
            name: p.name,
            hosts: p.hosts ?? [],
            connected: pcConnectedIds.includes(p.fp)
        }));
    }

    function _sendHelloAndTopics(devId) {
        sendToPhone(devId, {
            t: "hello",
            v: 1,
            name: hostName || "Desktop",
            caps: _buildCaps(),
            actions: _buildActions(),
            wake: (cfg.wakeOnLan ?? true) ? wakeTargets : [],
            routes: _buildRoutes(),
            pcLinks: _buildPcLinksPayload()
        });
        sendToPhone(devId, { t: "state", on: _buildStateOn() });
        _pushWorkspaces(devId);
        _pushAudio(devId);
        _pushPcMedia(devId, true);
        if (screenState === "live" || screenState === "ready") {
            sendToPhone(devId, { t: "mirror", on: screenTransport === "wifi" });
        }
    }

    function _pushStateToAll() {
        if (!anyConnected) return;
        sendToPhone("*", { t: "state", on: _buildStateOn() });
    }

    // ══════════════════════════════════════════════════════════════════════════
    // Public Controls (Pairing, Actions, Calls, Notifications, Files)
    // ══════════════════════════════════════════════════════════════════════════

    function openPairing() {
        pairingRequested = true;
        if (!helperInstalled) {
            statusMessage("Build ii_link first before pairing.", true);
            return;
        }
        if (helperReady) {
            _sendOp({ op: "pair" });
        } else {
            _pendingOps.push({ op: "pair" });
            _syncDaemon();
        }
    }

    function cancelPairing() {
        pairingRequested = false;
        pairingActive = false;
        if (helperProc.running) _sendOp({ op: "pairCancel" });
        _syncDaemon();
    }

    function unpairDevice(id) {
        if (!id) return;
        _sendOp({ op: "unpair", id: id });
        if (mountedFiles[id]) unmountPhoneFiles(id);
        connectedDevices = connectedDevices.filter(d => d.id !== id);
        allNotifications = allNotifications.filter(n => n.devId !== id);
        allNotifApps = allNotifApps.filter(a => a.devId !== id);
    }

    function kickDevice(id) {
        if (!id) return;
        _sendOp({ op: "kick", dev: id });
    }

    function selectDevice(id) {
        if (id === activeDeviceId) return;
        activeDeviceId = id;
        if (phonePerfSubscribed && id) {
            sendToPhone(id, { t: "sub", what: "phonePerf", on: true });
        }
    }

    function ringPhone(devId, forceOn) {
        const target = devId || activeDevice?.id;
        if (!target) return;
        const dev = connectedDevices.find(d => d.id === target);
        const nextOn = forceOn !== undefined ? !!forceOn : !(dev?.ringing ?? false);
        sendToPhone(target, { t: "act", a: "ring", on: nextOn });
    }

    function pingPhone(devId, text) {
        const target = devId || activeDevice?.id;
        if (!target) return;
        const msg = { t: "act", a: "ping" };
        if (text && String(text).trim().length > 0) msg.text = String(text).trim();
        sendToPhone(target, msg);
    }

    function sendUrl(devId, url) {
        const target = devId || activeDevice?.id;
        const u = String(url ?? "").trim();
        if (!target || !/^https?:\/\//i.test(u)) return;
        sendToPhone(target, { t: "act", a: "url", url: u });
    }

    function sendText(devId, text) {
        const target = devId || activeDevice?.id;
        const t = String(text ?? "");
        if (!target || t.length === 0) return;
        sendToPhone(target, { t: "act", a: "text", text: t });
    }

    function sendClipboard(devId) {
        const target = devId || activeDevice?.id;
        const txt = String(Quickshell.clipboardText ?? "");
        if (!target || txt.length === 0) return;
        sendText(target, txt);
    }

    function sendFile(devId, filePath) {
        const target = devId || activeDevice?.id;
        const cleanPath = _trimFile(filePath);
        if (!target || !cleanPath) return;
        const fid = _nextFileId++;
        _sendOp({ op: "sendFile", dev: target, id: fid, path: cleanPath, purpose: "share" });
        statusMessage(`Sending file to phone...`, false);
    }

    function openDownloadsFolder() {
        Quickshell.execDetached(["gio", "open", downloadsDir]);
    }

    // Notifications
    function dismissNotification(devId, key) {
        const target = devId || activeDevice?.id;
        if (!target || !key) return;
        sendToPhone(target, { t: "notifAct", key: key, a: "dismiss" });
        allNotifications = allNotifications.filter(n => !(n.devId === target && n.key === key));
    }

    function clearNotifications(devId) {
        const target = devId || activeDevice?.id;
        if (!target) return;
        const list = allNotifications.filter(n => n.devId === target);
        for (let i = 0; i < list.length; ++i) {
            sendToPhone(target, { t: "notifAct", key: list[i].key, a: "dismiss" });
        }
        allNotifications = allNotifications.filter(n => n.devId !== target);
    }

    function triggerNotificationAction(devId, key, actionIdx, replyText) {
        const target = devId || activeDevice?.id;
        if (!target || !key) return;
        const hasReply = replyText !== undefined && replyText !== null && String(replyText).trim().length > 0;
        const payload = {
            t: "notifAct",
            key: key,
            a: hasReply ? "reply" : "action",
            i: actionIdx
        };
        if (hasReply) payload.text = String(replyText).trim();
        sendToPhone(target, payload);
    }

    function toggleNotifAppFilter(devId, pkg, blocked) {
        const target = devId || activeDevice?.id;
        if (!target || !pkg) return;
        sendToPhone(target, { t: "notifFilter", pkg: pkg, blocked: !!blocked });
    }

    // Calls
    function answerCall() {
        if (!callDeviceId) return;
        sendToPhone(callDeviceId, { t: "phone", a: "answer" });
    }

    function endCall() {
        const target = callDeviceId || activeDevice?.id;
        if (!target) return;
        sendToPhone(target, { t: "phone", a: "end" });
    }

    function silenceCall() {
        if (!callDeviceId) return;
        sendToPhone(callDeviceId, { t: "phone", a: "silence" });
    }

    function dialNumber(number) {
        const target = activeDevice?.id;
        const clean = String(number ?? "").trim();
        if (!target || !clean) return;
        sendToPhone(target, { t: "phone", a: "dial", arg: clean });
    }

    // Phone perf subscription (only active while Stats view is visible)
    function setPhonePerfSubscribed(on) {
        if (phonePerfSubscribed === !!on) return;
        phonePerfSubscribed = !!on;
        const target = activeDevice?.id;
        if (target) sendToPhone(target, { t: "sub", what: "phonePerf", on: !!on });
    }

    // Phone storage SFTP mount
    function browsePhoneFiles(devId) {
        const target = devId || activeDevice?.id;
        if (!target) return;
        if (mountedFiles[target]?.mountPath) {
            Quickshell.execDetached(["gio", "open", mountedFiles[target].mountPath]);
            return;
        }
        sendToPhone(target, { t: "files", a: "start" });
    }

    function unmountPhoneFiles(devId) {
        const target = devId || activeDevice?.id;
        if (!target) return;
        const m = mountedFiles[target];
        if (m?.mountPath) {
            Quickshell.execDetached(["fusermount3", "-uz", m.mountPath]);
        }
        const next = Object.assign({}, mountedFiles);
        delete next[target];
        mountedFiles = next;
        sendToPhone(target, { t: "files", a: "stop" });
    }

    // ══════════════════════════════════════════════════════════════════════════
    // Webcam / Microphone / Second Screen Controls
    // ══════════════════════════════════════════════════════════════════════════

    function _findConnectedUsbFor(devId) {
        const dev = connectedDevices.find(d => d.id === devId);
        if (!dev) return null;
        return IiLinkUsbService.findUsbDevice(dev.model, dev.name);
    }

    function _ensureLinkUsbReverse(devId, callback) {
        const usb = _findConnectedUsbFor(devId);
        if (!usb || usb.status !== "device") {
            callback(false, "");
            return;
        }
        IiLinkUsbService.forwardReverse(usb.serial, readyPort, readyPort, (ok, _) => {
            if (ok) _linkReverseSerial = usb.serial;
            callback(ok, ok ? usb.serial : "");
        });
    }

    function toggleWebcam(devId) {
        const target = devId || activeDevice?.id;
        if (!target) return;
        if (cameraState === "live" || cameraState === "ready" || cameraState === "starting") {
            stopWebcam();
            return;
        }
        cameraError = "";
        cameraDevId = target;
        cameraState = "starting";
        sendToPhone(target, { t: "camera", a: "request" });
    }

    function stopWebcam() {
        const dev = cameraDevId || activeDevice?.id;
        _sendOp({ op: "camera", a: "stop" });
        if (dev) sendToPhone(dev, { t: "camera", a: "stop" });
        cameraState = "idle";
        cameraAsking = false;
        cameraDevId = "";
        cameraDeviceNode = "";
    }

    function setWebcamOption(devId, patch) {
        const target = devId || cameraDevId || activeDevice?.id;
        if (!target || !patch) return;
        const msg = Object.assign({ t: "camera", a: "set" }, patch);
        sendToPhone(target, msg);
    }

    function toggleMic(devId) {
        const target = devId || activeDevice?.id;
        if (!target) return;
        if (micState === "live" || micState === "ready" || micState === "starting") {
            stopMic();
            return;
        }
        micError = "";
        micDevId = target;
        micState = "starting";
        sendToPhone(target, { t: "mic", a: "request" });
    }

    function stopMic() {
        const dev = micDevId || activeDevice?.id;
        _sendOp({ op: "mic", a: "stop" });
        if (dev) sendToPhone(dev, { t: "mic", a: "stop" });
        micState = "idle";
        micAsking = false;
        micDevId = "";
    }

    function stopPhoneScreen() {
        const dev = screenDevId || activeDevice?.id;
        _sendOp({ op: "screen", a: "stop" });
        if (dev) {
            sendToPhone(dev, { t: "mirror", on: false });
            sendToPhone(dev, { t: "screen", state: "stopped", reason: "stopped" });
        }
        _cleanupScreenSession();
    }

    function startPhoneScreen(devId, opts) {
        const target = devId || activeDevice?.id;
        if (!target) return;
        if (!capsProbe.wfRecorder) {
            screenError = "wf-recorder is not installed";
            screenState = "error";
            if (opts?.fromPhone) sendToPhone(target, { t: "screen", err: "encoder" });
            return;
        }
        const options = opts ?? {};
        const mode = options.mode === "mirror" ? "mirror" : "extend";
        const orient = options.orient === "portrait" ? "portrait" : "landscape";
        const res = Number(options.res ?? 1) || 1;
        const fps = Number(options.fps ?? 60) || 60;
        const scale = Number(options.scale ?? 1) || 1;
        const side = options.side ?? "right";
        const bitrateMbps = Math.max(1, Math.min(80, Number(options.bitrate ?? 16) || 16));
        const adaptive = options.adaptive !== undefined ? !!options.adaptive : true;
        const reqTransport = options.transport ?? "auto";

        const usb = _findConnectedUsbFor(target);
        let useTransport = "wifi";
        if (reqTransport === "usb") {
            if (!IiLinkUsbService.adbAvailable) {
                screenError = "adb not found on PATH";
                screenState = "error";
                if (opts?.fromPhone) sendToPhone(target, { t: "screen", err: "adb" });
                return;
            }
            if (!usb) {
                screenError = "Phone not found on USB ADB";
                screenState = "error";
                if (opts?.fromPhone) sendToPhone(target, { t: "screen", err: "usb" });
                return;
            }
            if (usb.status !== "device") {
                screenError = "USB debugging unauthorized";
                screenState = "error";
                if (opts?.fromPhone) sendToPhone(target, { t: "screen", err: "unauthorized" });
                return;
            }
            useTransport = "usb";
        } else if (reqTransport === "wifi") {
            if (!(cfg.screen?.wireless ?? true)) {
                screenError = "Wireless second screen disabled";
                screenState = "error";
                if (opts?.fromPhone) sendToPhone(target, { t: "screen", err: "wireless" });
                return;
            }
            useTransport = "wifi";
        } else {
            if (usb && usb.status === "device" && IiLinkUsbService.adbAvailable) {
                useTransport = "usb";
            } else if (cfg.screen?.wireless ?? true) {
                useTransport = "wifi";
            } else {
                screenError = "Connect via USB or enable Wireless mirroring";
                screenState = "error";
                if (opts?.fromPhone) sendToPhone(target, { t: "screen", err: "usb" });
                return;
            }
        }

        // Clean any prior screen session
        if (screenState !== "idle") _cleanupScreenSession();

        const rawW = Number(options.w ?? 2400) || 2400;
        const rawH = Number(options.h ?? 1080) || 1080;
        let targetW = rawW;
        let targetH = rawH;
        let targetOutput = options.output || "";

        if (mode === "extend") {
            const longSide = Math.max(rawW, rawH);
            const shortSide = Math.min(rawW, rawH);
            const baseW = orient === "portrait" ? shortSide : longSide;
            const baseH = orient === "portrait" ? longSide : shortSide;
            targetW = Math.max(640, Math.round((baseW * res) / 2) * 2);
            targetH = Math.max(480, Math.round((baseH * res) / 2) * 2);
            targetOutput = "II-PHONE";
        } else {
            const mon = HyprlandData.monitors.find(m => m.name === targetOutput)
                ?? HyprlandData.monitors.find(m => m.focused)
                ?? HyprlandData.monitors[0];
            if (!mon) {
                screenError = "No active display output found";
                screenState = "error";
                if (opts?.fromPhone) sendToPhone(target, { t: "screen", err: "output" });
                return;
            }
            targetOutput = mon.name;
            targetW = Math.round(mon.width / 2) * 2;
            targetH = Math.round(mon.height / 2) * 2;
        }

        const sid = _nextSid++;
        const token = _randomToken(32);

        screenDevId = target;
        screenSid = sid;
        screenMode = mode;
        screenOrient = orient;
        screenTransport = useTransport;
        screenOutput = targetOutput;
        screenWidth = targetW;
        screenHeight = targetH;
        screenBitrateBps = bitrateMbps * 1000000;
        screenFps = fps;
        screenError = "";
        screenState = "starting";
        _screenToken = token;
        _screenAdbSerial = useTransport === "usb" && usb ? usb.serial : "";
        _screenParams = { mode, orient, scale, side, adaptive };

        sendToPhone(target, { t: "screen", state: "starting" });

        if (mode === "extend") {
            _createHeadlessOutputAndStart(targetOutput, targetW, targetH, fps, scale, side);
        } else {
            _armHelperScreenSession();
        }
    }

    function _createHeadlessOutputAndStart(outputName, w, h, fps, scale, side) {
        const anchor = HyprlandData.monitors.find(m => m.focused) ?? HyprlandData.monitors[0];
        let posX = 1920;
        let posY = 0;
        if (anchor) {
            const aw = Math.round((anchor.width || 1920) / (anchor.scale || 1));
            const ah = Math.round((anchor.height || 1080) / (anchor.scale || 1));
            const ax = anchor.x ?? 0;
            const ay = anchor.y ?? 0;
            const lw = Math.round(w / scale);
            const lh = Math.round(h / scale);
            if (side === "left") { posX = ax - lw; posY = ay + Math.round((ah - lh) / 2); }
            else if (side === "above") { posX = ax + Math.round((aw - lw) / 2); posY = ay - lh; }
            else if (side === "below") { posX = ax + Math.round((aw - lw) / 2); posY = ay + ah; }
            else { posX = ax + aw; posY = ay + Math.round((ah - lh) / 2); }
        }
        screenCreatedHeadless = true;
        const cmd = `hyprctl output create headless "${outputName}"; sleep 0.15; hyprctl keyword monitor "${outputName},${w}x${h}@${fps},${posX}x${posY},${scale}"`;
        screenSetupProc.command = ["bash", "-c", cmd];
        screenSetupProc.running = true;
    }

    function _armHelperScreenSession() {
        _sendOp({
            op: "screen",
            a: "start",
            transport: screenTransport === "usb" ? "usb" : "ws",
            dev: screenDevId,
            sid: screenSid,
            output: screenOutput,
            token: _screenToken,
            w: screenWidth,
            h: screenHeight,
            bitrate: screenBitrateBps,
            fps: screenFps,
            rate: screenFps,
            adaptive: _screenParams?.adaptive ?? true,
            codec: cfg.screen?.hevc ? "hevc" : "h264"
        });
    }

    function _cleanupScreenSession() {
        if (screenCreatedHeadless && screenOutput === "II-PHONE") {
            Quickshell.execDetached(["hyprctl", "output", "remove", "II-PHONE"]);
        }
        if (_screenAdbSerial && _screenUsbPort > 0) {
            IiLinkUsbService.removeReverse(_screenAdbSerial, _screenUsbPort);
        }
        screenCreatedHeadless = false;
        screenState = "idle";
        screenOutput = "";
        screenEncoder = "";
        screenAudioOn = false;
        _screenUsbPort = 0;
        _screenAdbSerial = "";
        screenDevId = "";
    }

    function _teardownAllMediaSessions() {
        if (cameraState !== "idle") stopWebcam();
        if (micState !== "idle") stopMic();
        if (screenState !== "idle") _cleanupScreenSession();
        const mounts = Object.keys(mountedFiles);
        for (let i = 0; i < mounts.length; ++i) {
            unmountPhoneFiles(mounts[i]);
        }
    }

    // ══════════════════════════════════════════════════════════════════════════
    // Multi-Host PC Link & Wake-on-LAN Controls
    // ══════════════════════════════════════════════════════════════════════════

    function openPcCode() {
        pcPairingRequested = true;
        const req = _nextPcReq++;
        if (!helperInstalled) return;
        const op = { op: "pcPairOpen", req: req, code: true };
        if (helperReady) _sendOp(op);
        else {
            _pendingOps.push(op);
            _syncDaemon();
        }
    }

    function cancelPcPairing() {
        pcPairingRequested = false;
        pcPairState = Object.assign({}, pcPairState, { active: false, secret: "" });
        if (helperProc.running) _sendOp({ op: "pcPairClose" });
        _syncDaemon();
    }

    function discoverPcs() {
        pcDiscovering = true;
        if (helperReady) _sendOp({ op: "pcDiscover" });
        else {
            _pendingOps.push({ op: "pcDiscover" });
            _syncDaemon();
        }
    }

    function joinPcCode(fp, hosts, port, secret, name) {
        const cleanSecret = String(secret ?? "").trim();
        if (!cleanSecret) return;
        const req = _nextPcReq++;
        const op = {
            op: "pcPairJoin",
            req: req,
            fp: String(fp ?? ""),
            hosts: Array.isArray(hosts) ? hosts : [String(hosts)],
            port: Number(port ?? 47210),
            secret: cleanSecret,
            name: String(name ?? "Peer PC")
        };
        if (helperReady) _sendOp(op);
        else {
            pcPairingRequested = true;
            _pendingOps.push(op);
            _syncDaemon();
        }
    }

    function wakePc(fp) {
        if (!fp) return;
        _sendOp({ op: "pcWake", pc: fp });
    }

    function unpairPc(fp) {
        if (!fp) return;
        _sendOp({ op: "pcUnpair", pc: fp });
        pcConnectedIds = pcConnectedIds.filter(id => id !== fp);
    }

    function sendPcFile(fp, filePath) {
        const cleanPath = _trimFile(filePath);
        if (!fp || !cleanPath) return;
        _sendOp({ op: "pcSendFile", pc: fp, path: cleanPath, id: String(_nextFileId++), purpose: "put" });
    }

    function sendPcClipboard(text) {
        if (!text || pcConnectedIds.length === 0) return;
        _sendOp({ op: "pcSend", pc: "*", m: { t: "clip", text: text } });
    }

    // ══════════════════════════════════════════════════════════════════════════
    // Helper Event Dispatcher
    // ══════════════════════════════════════════════════════════════════════════

    function _handleHelperLine(line) {
        if (!line || !line.trim()) return;
        let ev;
        try {
            ev = JSON.parse(line);
        } catch (e) {
            return;
        }
        const kind = ev.ev;
        if (kind === "ready") {
            helperReady = true;
            _restartBackoffMs = 1000;
            readyPort = ev.port ?? readyPort;
            fingerprint = ev.fp ?? "";
            hostName = ev.name ?? "Desktop";
            readyAddrs = ev.addrs ?? [];
            wakeTargets = ev.wake ?? [];
            discoveryOk = !!ev.discovery;
            _sendConfigOp();
            while (_pendingOps.length > 0) {
                const queued = _pendingOps.shift();
                helperProc.write(JSON.stringify(queued) + "\n");
            }
        } else if (kind === "peers") {
            pairedPeers = ev.list ?? [];
            hasPairedPeersOnDisk = pairedPeers.length > 0;
            if (!hasPairedPeersOnDisk && !pairingRequested && !hasPairedPcsOnDisk && !pcPairingRequested) {
                _syncDaemon();
            }
        } else if (kind === "pairing") {
            pairingActive = true;
            pairingUrl = ev.url ?? "";
            pairingQr = ev.qr ?? [];
            pairingExpires = ev.expires ?? 0;
        } else if (kind === "paired") {
            pairingRequested = false;
            statusMessage(`Paired ${ev.dev?.name ?? "phone"}`, false);
        } else if (kind === "pairingEnd") {
            pairingActive = false;
            pairingRequested = false;
            pairingQr = [];
            pairingUrl = "";
            if (!hasPairedPeersOnDisk && !hasPairedPcsOnDisk && !pcPairingRequested) _syncDaemon();
        } else if (kind === "connected") {
            _onDeviceConnected(ev);
        } else if (kind === "disconnected") {
            _onDeviceDisconnected(ev.dev);
        } else if (kind === "msg") {
            _handlePhoneMsg(ev.dev, ev.m ?? {});
        } else if (kind === "file") {
            _handleIncomingFile(ev);
        } else if (kind === "fileSent") {
            statusMessage("Sent file to phone", false);
        } else if (kind === "fileSendFailed") {
            statusMessage("Failed sending file to phone", true);
        } else if (kind === "camera") {
            if (ev.sid === cameraSid) {
                cameraState = "ready";
                const usb = _findConnectedUsbFor(ev.dev);
                sendToPhone(ev.dev, { t: "camera", state: "ready", token: ev.token, sid: ev.sid, usb: !!(usb && usb.status === "device") });
            }
        } else if (kind === "cameraLive") {
            if (ev.sid === cameraSid) {
                cameraState = "live";
                cameraSinkKind = ev.sink ?? "";
                sendToPhone(ev.dev, { t: "camera", state: "live", device: cameraDeviceNode || ev.sink || "pipewire", sid: ev.sid });
            }
        } else if (kind === "cameraEnd") {
            if (ev.sid === cameraSid || ev.dev === cameraDevId) {
                sendToPhone(ev.dev, { t: "camera", state: "stopped", reason: ev.reason ?? "stopped", sid: ev.sid });
                cameraState = "idle";
                cameraDevId = "";
                cameraAsking = false;
            }
        } else if (kind === "mic") {
            if (ev.sid === micSid) {
                micState = "ready";
                const usb = _findConnectedUsbFor(ev.dev);
                sendToPhone(ev.dev, { t: "mic", state: "ready", token: ev.token, sid: ev.sid, usb: !!(usb && usb.status === "device") });
            }
        } else if (kind === "micLive") {
            if (ev.sid === micSid) {
                micState = "live";
                micRate = ev.rate ?? 48000;
                sendToPhone(ev.dev, { t: "mic", state: "live", sid: ev.sid });
            }
        } else if (kind === "micEnd") {
            if (ev.sid === micSid || ev.dev === micDevId) {
                sendToPhone(ev.dev, { t: "mic", state: "stopped", reason: ev.reason ?? "stopped", sid: ev.sid });
                micState = "idle";
                micDevId = "";
                micAsking = false;
            }
        } else if (kind === "screen") {
            _handleScreenArmed(ev);
        } else if (kind === "screenLive") {
            if (ev.sid === screenSid) {
                screenState = "live";
                screenEncoder = ev.encoder ?? "";
                if (screenMode === "extend" && screenOutput) {
                    Quickshell.execDetached(["bash", "-c", `sleep 0.25 && hyprctl keyword device[ii-tools-screen]:output "${screenOutput}" >/dev/null 2>&1 || true`]);
                }
                sendToPhone(ev.dev, { t: "screen", state: "live", encoder: screenEncoder, mode: screenMode, output: screenOutput, orient: screenOrient });
                _pushScreenToolsState();
            }
        } else if (kind === "screenEnd") {
            if (ev.sid === screenSid) {
                sendToPhone(ev.dev, { t: "screen", state: "stopped", reason: ev.reason ?? "stopped" });
                sendToPhone(ev.dev, { t: "mirror", on: false });
                _cleanupScreenSession();
            }
        } else if (kind === "screenAudio") {
            if (ev.sid === screenSid) {
                screenAudioOn = !!ev.on;
                sendToPhone(ev.dev, { t: "screen", audio: screenAudioOn });
            }
        } else if (kind === "pcPeers") {
            pcPeers = ev.list ?? [];
            hasPairedPcsOnDisk = pcPeers.length > 0;
            if (anyConnected) _broadcastHello();
            if (!hasPairedPeersOnDisk && !pairingRequested && !hasPairedPcsOnDisk && !pcPairingRequested) _syncDaemon();
        } else if (kind === "pcConnected") {
            if (!pcConnectedIds.includes(ev.pc)) {
                pcConnectedIds = [...pcConnectedIds, ev.pc];
                if (anyConnected) _broadcastHello();
            }
        } else if (kind === "pcDisconnected") {
            pcConnectedIds = pcConnectedIds.filter(fp => fp !== ev.pc);
            if (anyConnected) _broadcastHello();
        } else if (kind === "pcPairOpen") {
            if (ev.err) {
                pcPairState = { active: false, secret: "", fp: "", port: 0, name: "", hosts: [], error: ev.err };
                pcPairingRequested = false;
            } else {
                pcPairState = {
                    active: true,
                    secret: ev.secret ?? "",
                    fp: ev.fp ?? "",
                    port: ev.port ?? 47210,
                    name: ev.name ?? "",
                    hosts: ev.hosts ?? [],
                    error: ""
                };
            }
        } else if (kind === "pcPaired") {
            pcPairingRequested = false;
            pcPairState = { active: false, secret: "", fp: "", port: 0, name: "", hosts: [], error: "" };
            statusMessage(`Linked with PC ${ev.name ?? ""}`, false);
        } else if (kind === "pcPairFailed") {
            pcPairingRequested = false;
            pcPairState = Object.assign({}, pcPairState, { active: false, error: ev.code ?? "failed" });
            statusMessage(`PC link failed (${ev.code ?? "error"})`, true);
        } else if (kind === "pcPairClosed") {
            pcPairingRequested = false;
            pcPairState = Object.assign({}, pcPairState, { active: false, secret: "" });
        } else if (kind === "pcFound") {
            pcDiscovering = false;
            pcFound = ev.list ?? [];
        } else if (kind === "pcMsg") {
            _handlePcMessage(ev.pc, ev.m ?? {});
        } else if (kind === "pcWoke") {
            statusMessage(ev.ok ? "Sent Wake-on-LAN packet" : "Wake-on-LAN failed (no MACs stored)", !ev.ok);
        } else if (kind === "error") {
            lastError = ev.msg ?? "Helper error";
            statusMessage(lastError, true);
        }
    }

    function _handleScreenArmed(ev) {
        if (ev.sid !== screenSid) return;
        const monitorsList = HyprlandData.monitors.map(m => ({ name: m.name, label: m.name, w: m.width, h: m.height, focused: !!m.focused }));
        if (screenTransport === "usb" && ev.port > 0) {
            _screenUsbPort = ev.port;
            IiLinkUsbService.forwardReverse(_screenAdbSerial, ev.port, ev.port, (ok, code) => {
                if (!ok) {
                    sendToPhone(screenDevId, { t: "screen", err: code || "usb" });
                    stopPhoneScreen();
                    return;
                }
                screenState = "ready";
                sendToPhone(screenDevId, {
                    t: "screen", state: "ready", transport: "usb", port: ev.port,
                    token: _screenToken, w: screenWidth, h: screenHeight,
                    mode: screenMode, output: screenOutput, orient: screenOrient, screens: monitorsList
                });
            });
        } else {
            screenState = "ready";
            sendToPhone(screenDevId, {
                t: "screen", state: "ready", transport: "wifi",
                token: _screenToken, w: screenWidth, h: screenHeight,
                mode: screenMode, output: screenOutput, orient: screenOrient, screens: monitorsList
            });
            sendToPhone(screenDevId, { t: "mirror", on: true });
        }
    }

    // ══════════════════════════════════════════════════════════════════════════
    // Device Connect / Disconnect & Message Handlers
    // ══════════════════════════════════════════════════════════════════════════

    function _onDeviceConnected(ev) {
        const entry = {
            id: ev.dev,
            name: ev.name || "Phone",
            model: ev.model || "",
            addr: ev.addr || "",
            caps: [],
            quiet: false,
            battery: null,
            signal: null,
            ringing: false,
            phonePerf: null,
            cameraStatus: null,
            micStatus: null
        };
        const rest = connectedDevices.filter(d => d.id !== ev.dev);
        connectedDevices = [...rest, entry];
        if (!activeDeviceId || !connectedDevices.some(d => d.id === activeDeviceId)) {
            activeDeviceId = ev.dev;
        }
        _sendHelloAndTopics(ev.dev);
        if ((cfg.notifications?.enable ?? true)) sendToPhone(ev.dev, { t: "get", what: "notifs" });
        if ((cfg.clipboard?.enable ?? true) && Quickshell.clipboardText) {
            sendToPhone(ev.dev, { t: "clip", text: String(Quickshell.clipboardText) });
        }
        IiLinkUsbService.refreshDevices();
    }

    function _onDeviceDisconnected(devId) {
        connectedDevices = connectedDevices.filter(d => d.id !== devId);
        allNotifications = allNotifications.filter(n => n.devId !== devId);
        allNotifApps = allNotifApps.filter(a => a.devId !== devId);
        const nextSubs = Object.assign({}, _perfSubscribers);
        delete nextSubs[devId];
        _perfSubscribers = nextSubs;
        if (callDeviceId === devId) {
            callState = "idle";
            callName = "";
            callDeviceId = "";
        }
        if (cameraDevId === devId) stopWebcam();
        if (micDevId === devId) stopMic();
        if (screenDevId === devId) _cleanupScreenSession();
        if (mountedFiles[devId]) {
            Quickshell.execDetached(["fusermount3", "-uz", mountedFiles[devId].mountPath]);
            const nextM = Object.assign({}, mountedFiles);
            delete nextM[devId];
            mountedFiles = nextM;
        }
        if (activeDeviceId === devId) activeDeviceId = connectedDevices[0]?.id ?? "";
    }

    function _updateDevice(devId, patch) {
        connectedDevices = connectedDevices.map(d => d.id === devId ? Object.assign({}, d, patch) : d);
    }

    function _handlePhoneMsg(devId, m) {
        const t = m.t;
        const dev = connectedDevices.find(d => d.id === devId);
        if (t === "caps") {
            const caps = m.caps ?? [];
            _updateDevice(devId, { caps: caps });
            if (caps.includes("notifs") && (cfg.notifications?.enable ?? true)) {
                sendToPhone(devId, { t: "get", what: "notifs" });
            }
            if (caps.includes("phonePerf") && phonePerfSubscribed && devId === activeDevice?.id) {
                sendToPhone(devId, { t: "sub", what: "phonePerf", on: true });
            }
        } else if (t === "quiet") {
            _updateDevice(devId, { quiet: !!m.on });
        } else if (t === "ping") {
            sendToPhone(devId, { t: "pong", id: m.id });
        } else if (t === "phoneData") {
            const patch = {};
            if (m.battery !== undefined) patch.battery = m.battery;
            if (m.signal !== undefined) patch.signal = m.signal;
            _updateDevice(devId, patch);
        } else if (t === "act") {
            if (m.ringing !== undefined) _updateDevice(devId, { ringing: !!m.ringing });
        } else if (t === "notifs") {
            const others = allNotifications.filter(n => n.devId !== devId);
            const incoming = (m.list ?? []).map(n => Object.assign({ devId: devId, devName: dev?.name ?? "Phone" }, n));
            allNotifications = [...incoming, ...others];
        } else if (t === "notif") {
            const n = m.n;
            if (!n) return;
            const entry = Object.assign({ devId: devId, devName: dev?.name ?? "Phone" }, n);
            const existed = allNotifications.some(x => x.devId === devId && x.key === n.key);
            allNotifications = [entry, ...allNotifications.filter(x => !(x.devId === devId && x.key === n.key))];
            if (!existed && (cfg.notifications?.enable ?? true) && capsProbe.notifySend && n.title) {
                Quickshell.execDetached([
                    "notify-send", "-a", n.app || dev?.name || "Phone",
                    String(n.title), String(n.text ?? "")
                ]);
            }
        } else if (t === "notifGone") {
            allNotifications = allNotifications.filter(n => !(n.devId === devId && n.key === m.key));
        } else if (t === "notifApps") {
            const others = allNotifApps.filter(a => a.devId !== devId);
            const apps = (m.list ?? []).map(a => Object.assign({ devId: devId }, a));
            allNotifApps = [...apps, ...others];
        } else if (t === "call") {
            callState = m.state ?? "idle";
            callName = m.name ?? "";
            callDeviceId = callState === "idle" ? "" : devId;
            callDeviceName = callState === "idle" ? "" : (dev?.name ?? "Phone");
        } else if (t === "phonePerf") {
            _updateDevice(devId, { phonePerf: m });
        } else if (t === "camera") {
            _handlePhoneCameraMsg(devId, m);
        } else if (t === "mic") {
            _handlePhoneMicMsg(devId, m);
        } else if (t === "screen") {
            _handlePhoneScreenMsg(devId, m);
        } else if (t === "files") {
            _handlePhoneFilesMsg(devId, dev, m);
        } else if (t === "cmd") {
            _handlePhoneCmd(devId, m);
        } else if (t === "sub") {
            if (m.what === "perf") {
                const next = Object.assign({}, _perfSubscribers);
                if (m.on) next[devId] = true; else delete next[devId];
                _perfSubscribers = next;
                if (m.on) _pushPerf();
            }
        } else if (t === "unsub") {
            if (m.what === "perf") {
                const next = Object.assign({}, _perfSubscribers);
                delete next[devId];
                _perfSubscribers = next;
            }
        } else if (t === "wakeFor") {
            if ((cfg.wakeOnLan ?? true) && Array.isArray(m.targets)) {
                _sendOp({ op: "wake", targets: m.targets });
            }
        }
    }

    function _handlePhoneCmd(devId, m) {
        const a = m.a;
        const id = m.id;
        const arg = m.arg;
        const replyOk = () => sendToPhone(devId, { t: "ok", id: id });
        const replyErr = code => sendToPhone(devId, { t: "err", id: id, code: code });

        if (a === "lock") {
            if (GlobalStates.screenLocked) { replyErr("locked"); return; }
            GlobalStates.screenLocked = true;
            _pushStateToAll();
            replyOk();
        } else if (a === "nightLight") {
            if (GlobalStates.screenLocked) { replyErr("locked"); return; }
            Hyprsunset.toggleTemperature();
            _pushStateToAll();
            replyOk();
        } else if (a === "micMute") {
            if (GlobalStates.screenLocked) { replyErr("locked"); return; }
            Audio.toggleMicMute();
            _pushStateToAll();
            replyOk();
        } else if (a === "easyEffects") {
            if (GlobalStates.screenLocked) { replyErr("locked"); return; }
            EasyEffects.toggle();
            _pushStateToAll();
            replyOk();
        } else if (a === "workspace") {
            if (GlobalStates.screenLocked) { replyErr("locked"); return; }
            const ws = Number(arg);
            if (!ws || ws < 1 || ws > 100) { replyErr("bad_arg"); return; }
            Hyprland.dispatch(`workspace ${ws}`);
            replyOk();
        } else if (a === "volume") {
            if (!(cfg.audio?.enable ?? true)) { replyErr("disabled"); return; }
            const node = Pipewire.nodes.values.find(n => n.id === arg?.id);
            if (!node || !node.audio) { replyErr("not_found"); return; }
            node.audio.volume = Math.max(0, Math.min(1.5, Number(arg.vol ?? 0)));
            replyOk();
        } else if (a === "mute") {
            if (!(cfg.audio?.enable ?? true)) { replyErr("disabled"); return; }
            const node = Pipewire.nodes.values.find(n => n.id === arg?.id);
            if (!node || !node.audio) { replyErr("not_found"); return; }
            node.audio.muted = !!arg.mute;
            replyOk();
        } else if (a === "default") {
            if (!(cfg.audio?.enable ?? true)) { replyErr("disabled"); return; }
            const node = Pipewire.nodes.values.find(n => n.id === arg);
            if (!node || !node.audio) { replyErr("not_found"); return; }
            if (node.isSink) Audio.setDefaultSink(node);
            else Audio.setDefaultSource(node);
            replyOk();
        } else if (a === "pcMedia") {
            if (!(cfg.pcMedia?.enable ?? true)) { replyErr("disabled"); return; }
            const p = _activePcMediaPlayer();
            if (!p) { replyErr("not_found"); return; }
            const op = arg?.a;
            if (op === "play") p.play();
            else if (op === "pause") p.pause();
            else if (op === "toggle") p.togglePlaying();
            else if (op === "next") p.next();
            else if (op === "previous") p.previous();
            else if (op === "seek") {
                if (!p.canSeek) { replyErr("unsupported"); return; }
                p.position = Number(arg?.value ?? 0) / 1000.0;
            } else { replyErr("bad_arg"); return; }
            replyOk();
        } else if (a === "clip") {
            if (GlobalStates.screenLocked) { replyErr("locked"); return; }
            if (!(cfg.clipboard?.enable ?? true)) { replyErr("disabled"); return; }
            const txt = String(arg?.text ?? "");
            _setLocalClipboardText(txt);
            replyOk();
        } else if (a === "share") {
            if (GlobalStates.screenLocked) { replyErr("locked"); return; }
            if (!(cfg.share?.enable ?? true)) { replyErr("disabled"); return; }
            const txt = String(arg?.text ?? "").trim();
            if (arg?.to === "browser" && /^https?:\/\//i.test(txt)) {
                Quickshell.execDetached(["xdg-open", txt]);
                replyOk();
            } else if (txt) {
                _setLocalClipboardText(txt);
                if (capsProbe.notifySend) {
                    Quickshell.execDetached(["notify-send", "Shared from phone (copied)", txt]);
                }
                replyOk();
            } else {
                replyErr("bad_arg");
            }
        } else if (a === "power") {
            if (!(cfg.remote?.power)) { replyErr("disabled"); return; }
            if (GlobalStates.screenLocked) { replyErr("locked"); return; }
            if (arg !== "poweroff" && arg !== "reboot") { replyErr("bad_arg"); return; }
            replyOk();
            Quickshell.execDetached(["bash", "-c", `sleep 0.8 && systemctl ${arg}`]);
        } else if (a === "brightness") {
            if (GlobalStates.screenLocked) { replyErr("locked"); return; }
            const focused = Hyprland.focusedMonitor?.name;
            const mon = Brightness.monitors.find(mon => mon.screen?.name === focused);
            if (!mon) { replyErr("not_found"); return; }
            mon.setBrightness(Math.max(0.01, Math.min(1.0, Number(arg ?? 0.5))));
            replyOk();
        } else if (a === "night") {
            if (GlobalStates.screenLocked) { replyErr("locked"); return; }
            Hyprsunset.toggleTemperature(!!arg);
            _pushStateToAll();
            replyOk();
        } else if (a === "nightTemp") {
            if (GlobalStates.screenLocked) { replyErr("locked"); return; }
            const temp = Math.max(1200, Math.min(6500, Math.round(Number(arg ?? 5000))));
            Config.options.light.night.colorTemperature = temp;
            if (Hyprsunset.temperatureActive) {
                Quickshell.execDetached(["hyprctl", "hyprsunset", "temperature", String(temp)]);
            }
            replyOk();
        } else {
            replyErr("unknown_action");
        }
    }

    function _handlePhoneCameraMsg(devId, m) {
        if (m.status) _updateDevice(devId, { cameraStatus: m.status });
        if (m.asking !== undefined) cameraAsking = !!m.asking;
        if (m.a === "start") {
            if (!(cfg.camera?.enable ?? true) || !capsProbe.ffmpeg) {
                sendToPhone(devId, { t: "camera", err: capsProbe.ffmpeg ? "disabled" : "deps" });
                cameraState = "error";
                return;
            }
            const sinkMode = cfg.camera?.output ?? "auto";
            const usePipewire = sinkMode === "pipewire" || (sinkMode === "auto" && (capsProbe.v4l2Devices?.length ?? 0) === 0);
            if (usePipewire && !capsProbe.gst) {
                cameraError = "Needs v4l2loopback or gstreamer";
                cameraState = "error";
                sendToPhone(devId, { t: "camera", err: "deps" });
                return;
            }
            const sid = _nextSid++;
            cameraSid = sid;
            cameraDevId = devId;
            cameraState = "starting";
            const devNode = cfg.camera?.device || capsProbe.v4l2Devices?.[0] || "/dev/video0";
            cameraDeviceNode = usePipewire ? "" : devNode;
            _ensureLinkUsbReverse(devId, (_, serial) => {
                _cameraAdbSerial = serial;
                const op = {
                    op: "camera", a: "arm", dev: devId, sid: sid,
                    mirror: !!(m.status?.mirror), rotate: 0
                };
                if (usePipewire) op.sink = "pipewire";
                else op.device = devNode;
                _sendOp(op);
            });
        } else if (m.a === "stop") {
            _sendOp({ op: "camera", a: "stop" });
            cameraState = "idle";
            cameraAsking = false;
            cameraDevId = "";
        }
    }

    function _handlePhoneMicMsg(devId, m) {
        if (m.status) _updateDevice(devId, { micStatus: m.status });
        if (m.asking !== undefined) micAsking = !!m.asking;
        if (m.err) {
            micError = String(m.err);
            micState = "error";
            micAsking = false;
            _sendOp({ op: "mic", a: "stop" });
            return;
        }
        if (m.a === "start") {
            if (!(cfg.mic?.enable ?? true) || !capsProbe.pwCat) {
                sendToPhone(devId, { t: "mic", err: "disabled" });
                micState = "error";
                return;
            }
            const sid = _nextSid++;
            micSid = sid;
            micDevId = devId;
            micState = "starting";
            _ensureLinkUsbReverse(devId, (_, serial) => {
                _micAdbSerial = serial;
                _sendOp({ op: "mic", a: "arm", dev: devId, sid: sid });
            });
        } else if (m.a === "stop") {
            _sendOp({ op: "mic", a: "stop" });
            micState = "idle";
            micAsking = false;
            micDevId = "";
        }
    }

    function _handlePhoneScreenMsg(devId, m) {
        const a = m.a;
        if (a === "start") {
            startPhoneScreen(devId, Object.assign({}, m, { fromPhone: true }));
        } else if (a === "stop") {
            stopPhoneScreen();
        } else if (a === "monitors") {
            const list = HyprlandData.monitors.map(mon => ({ name: mon.name, label: mon.name, w: mon.width, h: mon.height, focused: !!mon.focused }));
            sendToPhone(devId, { t: "screen", monitors: list });
        } else if (a === "switch" && screenState !== "idle") {
            const mons = HyprlandData.monitors;
            let nextOut = m.output;
            if (nextOut === "next" && mons.length > 0) {
                const idx = mons.findIndex(mon => mon.name === screenOutput);
                nextOut = mons[(idx + 1) % mons.length].name;
            }
            const mon = mons.find(mon => mon.name === nextOut);
            if (mon) {
                screenOutput = mon.name;
                screenWidth = Math.round(mon.width / 2) * 2;
                screenHeight = Math.round(mon.height / 2) * 2;
                _sendOp({ op: "screen", a: "output", output: mon.name });
                sendToPhone(devId, { t: "screen", state: "size", w: screenWidth, h: screenHeight, output: mon.name, orient: screenOrient });
                _pushScreenToolsState();
            }
        } else if (a === "orient" && screenMode === "extend" && screenState !== "idle") {
            const toPortrait = m.to === "portrait";
            const newW = screenHeight;
            const newH = screenWidth;
            screenOrient = toPortrait ? "portrait" : "landscape";
            screenWidth = newW;
            screenHeight = newH;
            Quickshell.execDetached(["hyprctl", "keyword", "monitor", `${screenOutput},${newW}x${newH}@${screenFps},auto,${_screenParams?.scale ?? 1}`]);
            sendToPhone(devId, { t: "screen", state: "size", w: newW, h: newH, output: screenOutput, orient: screenOrient });
        } else if (a === "workspace" && screenOutput) {
            Hyprland.dispatch(`focusmonitor ${screenOutput}`);
            const to = m.to;
            if (to === "next") Hyprland.dispatch("workspace m+1");
            else if (to === "prev") Hyprland.dispatch("workspace m-1");
            else if (Number(to) >= 1) Hyprland.dispatch(`workspace ${Number(to)}`);
        } else if (a === "launcher" && screenOutput) {
            Hyprland.dispatch(`focusmonitor ${screenOutput}`);
            GlobalStates.overviewOpen = !GlobalStates.overviewOpen;
        } else if (a === "audio" && screenTransport === "wifi") {
            if (!(cfg.screen?.wireless ?? true) || !capsProbe.ffmpeg) {
                sendToPhone(devId, { t: "screen", audio: false });
                return;
            }
            const monSrc = Audio.sink?.name ? `${Audio.sink.name}.monitor` : "@DEFAULT_MONITOR@";
            _sendOp({ op: "screen", a: "audio", on: !!m.on, source: monSrc });
        }
    }

    function _handlePhoneFilesMsg(devId, dev, m) {
        if (m.err) {
            statusMessage(`Phone files error: ${m.err}`, true);
            return;
        }
        if (!m.port || !m.password || !m.hostKey) return;
        const addr = dev?.addr || "127.0.0.1";
        const hostForSshfs = addr.includes(":") ? `[${addr}]` : addr;
        const safeName = (dev?.name || devId).replace(/[^a-zA-Z0-9._-]/g, "_");
        const knownHosts = `${stateDir}/files_known_hosts`;
        const runtimeDir = Quickshell.env("XDG_RUNTIME_DIR") || `/tmp`;
        const mountPath = `${runtimeDir}/ii-tools/${safeName}`;
        const openRel = (m.paths && m.paths.length > 0) ? m.paths[0].replace(/^\/+/, "") : "";
        const script = [
            'set -e',
            'mkdir -p "$(dirname "$1")" "$2"',
            'grep -vF "$3 " "$1" 2>/dev/null > "$1.tmp" || true',
            'printf "%s %s\n" "$3" "$4" >> "$1.tmp"',
            'mv -f "$1.tmp" "$1"',
            'chmod 600 "$1"',
            'printf "%s\n" "$5" | sshfs -o password_stdin,StrictHostKeyChecking=yes,UserKnownHostsFile="$1",port="$6",reconnect,ServerAliveInterval=15 "$7@$8:/" "$2"',
            'gio open "$2/$9" >/dev/null 2>&1 &'
        ].join("\n");
        const khEntry = `[${addr}]:${m.port}`;
        Quickshell.execDetached([
            "bash", "-c", script, "ii-mount",
            knownHosts, mountPath, khEntry, m.hostKey, m.password,
            String(m.port), String(m.user || "iitools"), hostForSshfs, openRel
        ]);
        const next = Object.assign({}, mountedFiles);
        next[devId] = { mountPath: mountPath, port: m.port };
        mountedFiles = next;
    }

    function _handleIncomingFile(ev) {
        const purpose = ev.purpose;
        if (purpose === "share") {
            const script = [
                'set -e',
                'src="$1"; dstdir="$2"; raw="$3"',
                'mkdir -p "$dstdir"',
                'base="${raw%.*}"; ext=""',
                'if [[ "$raw" == *.* && "$raw" != .* ]]; then ext=".${raw##*.}"; else base="$raw"; fi',
                'target="$dstdir/$raw"; n=1',
                'while [[ -e "$target" ]]; do target="$dstdir/${base} (${n})${ext}"; n=$((n+1)); done',
                'mv -f "$src" "$target" && chmod 0644 "$target"',
                'command -v notify-send >/dev/null 2>&1 && notify-send "File received from phone" "$(basename "$target")" || true'
            ].join("\n");
            Quickshell.execDetached(["bash", "-c", script, "ii-share", ev.path, downloadsDir, ev.name || "file"]);
            sendToPhone(ev.dev, { t: "ok", id: ev.id });
        } else if (purpose === "clip") {
            const script = [
                'if command -v magick >/dev/null 2>&1; then magick "$1" png:- | wl-copy --type image/png; ' +
                'elif command -v wl-copy >/dev/null 2>&1; then wl-copy --type image/png < "$1"; fi; rm -f "$1"'
            ].join("\n");
            Quickshell.execDetached(["bash", "-c", script, "ii-clip", ev.path]);
            sendToPhone(ev.dev, { t: "ok", id: ev.id });
        } else {
            Quickshell.execDetached(["rm", "-f", ev.path]);
            sendToPhone(ev.dev, { t: "ok", id: ev.id });
        }
    }

    function _handlePcMessage(pcFp, m) {
        if (m.t === "clip" && (cfg.clipboard?.enable ?? true) && m.text !== undefined) {
            _setLocalClipboardText(String(m.text));
        } else if (m.t === "file" && m.path) {
            const script = [
                'mkdir -p "$2" && mv -f "$1" "$2/$(basename "$3")" && chmod 0644 "$2/$(basename "$3")" || true',
                'command -v notify-send >/dev/null 2>&1 && notify-send "File from linked PC" "$(basename "$3")" || true'
            ].join("\n");
            Quickshell.execDetached(["bash", "-c", script, "ii-pcfile", m.path, downloadsDir, m.name || "file"]);
        } else if (m.t === "mediaHandoff" && m.url && /^https?:\/\//i.test(m.url)) {
            Quickshell.execDetached(["xdg-open", m.url]);
        }
    }

    // ══════════════════════════════════════════════════════════════════════════
    // Live Sync Helpers (Workspaces, Audio, Media, Perf, ScreenTools, Clipboard)
    // ══════════════════════════════════════════════════════════════════════════

    function _pushWorkspaces(targetDev) {
        if (!anyConnected || !(cfg.remote?.enable ?? true)) return;
        const list = (HyprlandData.workspaces ?? [])
            .filter(w => (w.id ?? 0) > 0)
            .map(w => ({ id: w.id, windows: w.windows ?? 0 }))
            .sort((a, b) => a.id - b.id);
        sendToPhone(targetDev || "*", {
            t: "workspaces",
            active: HyprlandData.activeWorkspace?.id ?? 1,
            list: list
        });
    }

    function _pushAudio(targetDev) {
        if (!anyConnected || !(cfg.audio?.enable ?? true)) return;
        const mapDev = (node, isApp) => ({
            id: node.id,
            name: isApp ? Audio.appNodeDisplayName(node) : Audio.friendlyDeviceName(node),
            vol: Math.max(0, Math.min(1.5, Number(node.audio?.volume ?? 0))),
            mute: !!(node.audio?.muted)
        });
        sendToPhone(targetDev || "*", {
            t: "audio",
            out: Audio.sink?.id ?? -1,
            in: Audio.source?.id ?? -1,
            outputs: (Audio.outputDevices ?? []).map(n => mapDev(n, false)),
            inputs: (Audio.inputDevices ?? []).map(n => mapDev(n, false)),
            apps: (Audio.outputAppNodes ?? []).map(n => mapDev(n, true)),
            ee: EasyEffects.available ? { on: EasyEffects.active, preset: "", presets: [] } : null
        });
    }

    function _activePcMediaPlayer() {
        const players = (MprisController.players ?? []).filter(p => !String(p?.dbusName ?? "").includes("iitools_"));
        const active = MprisController.activePlayer;
        if (active && !String(active.dbusName ?? "").includes("iitools_")) return active;
        return players.find(p => p.playbackState === MprisPlaybackState.Playing) ?? players[0] ?? null;
    }

    function _pushPcMedia(targetDev, force) {
        if (!anyConnected || !(cfg.pcMedia?.enable ?? true)) return;
        const p = _activePcMediaPlayer();
        if (!p || !(p.trackTitle || p.identity)) {
            if (force || _lastSentMediaSignature !== "off") {
                _lastSentMediaSignature = "off";
                sendToPhone(targetDev || "*", { t: "pcMedia", on: false });
            }
            return;
        }
        const sig = `${p.dbusName}|${p.trackTitle}|${p.trackArtist}|${p.playbackState}`;
        if (!force && sig === _lastSentMediaSignature) return;
        _lastSentMediaSignature = sig;
        sendToPhone(targetDev || "*", {
            t: "pcMedia",
            on: true,
            id: p.dbusName ?? "pc",
            app: p.identity ?? "Media",
            title: p.trackTitle ?? "",
            artist: p.trackArtist ?? "",
            album: p.trackAlbum ?? "",
            playing: p.playbackState === MprisPlaybackState.Playing,
            position: Math.max(0, Math.round((p.position ?? 0) * 1000)),
            length: Math.max(0, Math.round((p.length ?? 0) * 1000)),
            rate: p.rate ?? 1.0,
            canPlay: !!p.canPlay,
            canPause: !!p.canPause,
            canNext: !!p.canGoNext,
            canPrevious: !!p.canGoPrevious,
            canSeek: !!p.canSeek,
            art: "",
            track: p.trackTitle ? `${p.trackTitle}_${p.trackArtist}` : ""
        });
    }

    function _pushPerf() {
        const subs = Object.keys(_perfSubscribers);
        if (subs.length === 0 || !(cfg.perf?.enable ?? true)) return;
        const payload = {
            t: "perf",
            cpu: { usage: Math.round((ResourceUsage.cpuUsage ?? 0) * 100) },
            ram: {
                used: Math.round((ResourceUsage.memoryUsed ?? 0) * 1024),
                total: Math.round((ResourceUsage.memoryTotal ?? 1) * 1024),
                swapUsed: Math.round((ResourceUsage.swapUsed ?? 0) * 1024),
                swapTotal: Math.round((ResourceUsage.swapTotal ?? 0) * 1024)
            },
            battery: Battery.available ? {
                percent: Math.round((Battery.percentage ?? 0) * 100),
                charging: !!Battery.isCharging,
                energy: UPower.displayDevice?.energy ?? 0,
                rate: Battery.energyRate ?? 0,
                timeLeft: Battery.timeToEmpty ?? 0
            } : null
        };
        for (let i = 0; i < subs.length; ++i) {
            sendToPhone(subs[i], payload);
        }
    }

    function _pushScreenToolsState() {
        if (!screenDevId || (screenState !== "live" && screenState !== "ready")) return;
        const wss = (HyprlandData.workspaces ?? [])
            .filter(w => (w.id ?? 0) > 0 && (!screenOutput || w.monitor === screenOutput))
            .map(w => ({ id: w.id, name: String(w.id), active: w.id === HyprlandData.activeWorkspace?.id, windows: w.windows ?? 0 }))
            .sort((a, b) => a.id - b.id);
        const wins = (HyprlandData.windowList ?? []).slice(0, 16).map(win => ({
            addr: win.address ?? "",
            cls: win["class"] ?? "",
            title: win.title ?? "",
            active: false,
            ws: win.workspace?.id ?? 1
        }));
        sendToPhone(screenDevId, {
            t: "screen",
            workspaces: wss,
            windows: wins,
            family: Config.options?.panelFamily ?? "ii",
            savedFamily: "",
            floatWindows: false
        });
    }

    function _setLocalClipboardText(txt) {
        _lastRemoteClipText = txt;
        _lastRemoteClipMs = Date.now();
        _lastClipText = txt;
        if (txt.length === 0) {
            Quickshell.execDetached(["wl-copy", "--clear"]);
        } else {
            Quickshell.execDetached(["wl-copy", "--", txt]);
        }
    }

    function _randomToken(len) {
        const chars = "0123456789abcdef";
        let out = "";
        for (let i = 0; i < len; ++i) out += chars[Math.floor(Math.random() * chars.length)];
        return out;
    }

    // ══════════════════════════════════════════════════════════════════════════
    // File Watchers, Processes, Timers & Signal Connections
    // ══════════════════════════════════════════════════════════════════════════

    FileView {
        id: peersFileView
        path: root.peersFileExists ? Qt.resolvedUrl(root.peersJsonPath) : ""
        watchChanges: true
        onLoaded: {
            try {
                const d = JSON.parse(peersFileView.text());
                root.hasPairedPeersOnDisk = Array.isArray(d?.peers) ? d.peers.length > 0 : (d && typeof d === "object" && Object.keys(d).length > 0);
            } catch (_) {
                root.hasPairedPeersOnDisk = peersFileView.text().trim().length > 2;
            }
            root._syncDaemon();
        }
        onLoadFailed: _ => {
            root.hasPairedPeersOnDisk = false;
            root._syncDaemon();
        }
        onFileChanged: peersFileView.reload()
    }

    FileView {
        id: pcsFileView
        path: root.pcsFileExists ? Qt.resolvedUrl(root.pcsJsonPath) : ""
        watchChanges: true
        onLoaded: {
            try {
                const d = JSON.parse(pcsFileView.text());
                root.hasPairedPcsOnDisk = Array.isArray(d?.peers) ? d.peers.length > 0 : (d && typeof d === "object" && Object.keys(d).length > 0);
            } catch (_) {
                root.hasPairedPcsOnDisk = pcsFileView.text().trim().length > 2;
            }
            root._syncDaemon();
        }
        onLoadFailed: _ => {
            root.hasPairedPcsOnDisk = false;
            root._syncDaemon();
        }
        onFileChanged: pcsFileView.reload()
    }

    Process {
        id: envProbeProc
        command: ["bash", "-c", [
            'bin=$(command -v ii_link 2>/dev/null || true)',
            'data_bin="${XDG_DATA_HOME:-$HOME/.local/share}/ii-link/ii_link"',
            'if [[ -z "$bin" && -x "$data_bin" ]]; then bin="$data_bin"; fi',
            'echo "BIN=$bin"',
            'test -f "${XDG_STATE_HOME:-$HOME/.local/state}/quickshell/user/iilink/peers.json" && echo "PEERS_FILE=1" || echo "PEERS_FILE=0"',
            'test -f "${XDG_STATE_HOME:-$HOME/.local/state}/quickshell/user/iilink/pcs.json" && echo "PCS_FILE=1" || echo "PCS_FILE=0"',
            'for cmd in pw-cat ffmpeg wf-recorder gst-launch-1.0 sshfs fusermount3 wl-copy notify-send gio; do',
            '  command -v "$cmd" >/dev/null 2>&1 && echo "CMD_$cmd=1" || echo "CMD_$cmd=0"',
            'done',
            'test -w /dev/uinput && echo "UINPUT=1" || echo "UINPUT=0"',
            'v4l=""',
            'for d in /sys/class/video4linux/video*; do',
            '  [[ -f "$d/name" ]] || continue',
            '  name=$(tr "[:upper:]" "[:lower:]" < "$d/name")',
            '  if [[ "$name" == *v4l2loopback* || "$name" == *loopback* || "$name" == *ii-tools* || "$name" == *dummy* ]]; then',
            '    node="/dev/$(basename "$d")"',
            '    [[ -w "$node" ]] && v4l="${v4l:+$v4l,}$node"',
            '  fi',
            'done',
            'echo "V4L=$v4l"'
        ].join("\n")]
        stdout: StdioCollector {
            onStreamFinished: {
                const lines = text.split("\n");
                let nextProbe = Object.assign({}, root.capsProbe);
                let foundBin = "";
                for (let i = 0; i < lines.length; ++i) {
                    const line = lines[i].trim();
                    if (line.startsWith("BIN=")) foundBin = line.slice(4);
                    else if (line === "PEERS_FILE=1") root.peersFileExists = true;
                    else if (line === "PEERS_FILE=0") root.peersFileExists = false;
                    else if (line === "PCS_FILE=1") root.pcsFileExists = true;
                    else if (line === "PCS_FILE=0") root.pcsFileExists = false;
                    else if (line === "CMD_pw-cat=1") nextProbe.pwCat = true;
                    else if (line === "CMD_pw-cat=0") nextProbe.pwCat = false;
                    else if (line === "CMD_ffmpeg=1") nextProbe.ffmpeg = true;
                    else if (line === "CMD_ffmpeg=0") nextProbe.ffmpeg = false;
                    else if (line === "CMD_wf-recorder=1") nextProbe.wfRecorder = true;
                    else if (line === "CMD_wf-recorder=0") nextProbe.wfRecorder = false;
                    else if (line === "CMD_gst-launch-1.0=1") nextProbe.gst = true;
                    else if (line === "CMD_gst-launch-1.0=0") nextProbe.gst = false;
                    else if (line === "CMD_sshfs=1") nextProbe.sshfs = true;
                    else if (line === "CMD_sshfs=0") nextProbe.sshfs = false;
                    else if (line === "CMD_fusermount3=1") nextProbe.fusermount3 = true;
                    else if (line === "CMD_fusermount3=0") nextProbe.fusermount3 = false;
                    else if (line === "CMD_wl-copy=1") nextProbe.wlCopy = true;
                    else if (line === "CMD_wl-copy=0") nextProbe.wlCopy = false;
                    else if (line === "CMD_notify-send=1") nextProbe.notifySend = true;
                    else if (line === "CMD_notify-send=0") nextProbe.notifySend = false;
                    else if (line === "CMD_gio=1") nextProbe.gio = true;
                    else if (line === "CMD_gio=0") nextProbe.gio = false;
                    else if (line === "UINPUT=1") nextProbe.uinputWritable = true;
                    else if (line === "UINPUT=0") nextProbe.uinputWritable = false;
                    else if (line.startsWith("V4L=")) {
                        const raw = line.slice(4);
                        nextProbe.v4l2Devices = raw.length > 0 ? raw.split(",") : [];
                    }
                }
                root.capsProbe = nextProbe;
                root.helperBinPath = foundBin;
                root._syncDaemon();
                if (root.anyConnected) root._broadcastHello();
            }
        }
    }

    Process {
        id: buildProc
        command: ["bash", root.buildScriptPath]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: line => { root.buildLog += line + "\n"; }
        }
        stderr: SplitParser {
            splitMarker: "\n"
            onRead: line => { root.buildLog += line + "\n"; }
        }
        onExited: (exitCode, _) => {
            root.buildingHelper = false;
            if (exitCode === 0) {
                root.statusMessage("ii_link built successfully", false);
                root.probeEnvironment();
            } else {
                root.statusMessage(`ii_link build failed (exit ${exitCode})`, true);
            }
        }
    }

    Process {
        id: helperProc
        stdinEnabled: true
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: line => root._handleHelperLine(line)
        }
        stderr: SplitParser {
            splitMarker: "\n"
            onRead: line => {
                if (line.trim()) root.lastError = line.trim();
            }
        }
        onExited: (exitCode, _) => {
            root.helperReady = false;
            root.pairingActive = false;
            root.connectedDevices = [];
            if (root.wantsDaemon) {
                restartTimer.interval = root._restartBackoffMs;
                root._restartBackoffMs = Math.min(15000, root._restartBackoffMs * 2);
                restartTimer.start();
            }
        }
    }

    Process {
        id: screenSetupProc
        onExited: (exitCode, _) => {
            if (root.screenState !== "starting") return;
            if (exitCode !== 0) {
                root.screenError = "Failed creating virtual monitor II-PHONE";
                root.screenState = "error";
                root.sendToPhone(root.screenDevId, { t: "screen", err: "output" });
                root._cleanupScreenSession();
                return;
            }
            root._armHelperScreenSession();
        }
    }

    Timer {
        id: restartTimer
        repeat: false
        onTriggered: root._syncDaemon()
    }

    Timer {
        id: audioDebounceTimer
        interval: 60
        repeat: false
        onTriggered: root._pushAudio()
    }

    Timer {
        id: mediaDebounceTimer
        interval: 150
        repeat: false
        onTriggered: root._pushPcMedia()
    }

    Timer {
        id: clipDebounceTimer
        interval: 250
        repeat: false
        onTriggered: {
            const txt = String(Quickshell.clipboardText ?? "");
            if (txt.length === 0 || txt === root._lastClipText) return;
            if (Date.now() - root._lastRemoteClipMs < 1500 && txt === root._lastRemoteClipText) return;
            root._lastClipText = txt;
            if (root.anyConnected && (root.cfg.clipboard?.enable ?? true)) {
                root.sendToPhone("*", { t: "clip", text: txt });
            }
            if (root.pcConnectedIds.length > 0 && (root.cfg.clipboard?.enable ?? true)) {
                root.sendPcClipboard(txt);
            }
        }
    }

    Timer {
        id: perfPushTimer
        interval: 1000
        repeat: true
        running: root.anyConnected && Object.keys(root._perfSubscribers).length > 0 && (root.cfg.perf?.enable ?? true)
        onTriggered: root._pushPerf()
    }

    PwObjectTracker {
        objects: root.anyConnected
            ? [...(Audio.outputDevices ?? []), ...(Audio.inputDevices ?? []), ...(Audio.outputAppNodes ?? [])]
            : []
    }

    Connections {
        target: TailscaleService
        function onConnectedChanged() { if (root.anyConnected) root._broadcastHello(); }
        function onSelfNodeChanged() { if (root.anyConnected) root._broadcastHello(); }
    }

    Connections {
        target: GlobalStates
        function onScreenLockedChanged() { root._pushStateToAll(); }
    }

    Connections {
        target: Hyprsunset
        function onTemperatureActiveChanged() { root._pushStateToAll(); }
    }

    Connections {
        target: Audio.source?.audio ?? null
        function onMutedChanged() { root._pushStateToAll(); }
    }

    Connections {
        target: EasyEffects
        function onActiveChanged() {
            root._pushStateToAll();
            if (root.anyConnected) audioDebounceTimer.restart();
        }
    }

    Connections {
        target: HyprlandData
        function onWorkspacesChanged() { root._pushWorkspaces(); }
        function onActiveWorkspaceChanged() { root._pushWorkspaces(); }
        function onWindowListChanged() {
            if (root.screenState === "live" || root.screenState === "ready") {
                root._pushScreenToolsState();
            }
        }
    }

    Connections {
        target: Audio
        function onSinkChanged() { if (root.anyConnected) audioDebounceTimer.restart(); }
        function onSourceChanged() { if (root.anyConnected) audioDebounceTimer.restart(); }
        function onOutputDevicesChanged() { if (root.anyConnected) audioDebounceTimer.restart(); }
        function onInputDevicesChanged() { if (root.anyConnected) audioDebounceTimer.restart(); }
        function onOutputAppNodesChanged() { if (root.anyConnected) audioDebounceTimer.restart(); }
    }

    Connections {
        target: MprisController
        function onActivePlayerChanged() { if (root.anyConnected) mediaDebounceTimer.restart(); }
        function onPlayersChanged() { if (root.anyConnected) mediaDebounceTimer.restart(); }
    }

    Connections {
        target: root.trackedPcPlayer
        function onPlaybackStateChanged() { if (root.anyConnected) mediaDebounceTimer.restart(); }
        function onTrackTitleChanged() { if (root.anyConnected) mediaDebounceTimer.restart(); }
        function onTrackArtistChanged() { if (root.anyConnected) mediaDebounceTimer.restart(); }
    }

    Connections {
        target: Config.options?.iiTools ?? null
        function onEnableChanged() { root._syncDaemon(); }
        function onAwayFromHomeChanged() { root._broadcastHello(); }
        function onWakeOnLanChanged() { root._broadcastHello(); }
        function onPcLinkChanged() { root._sendConfigOp(); root._broadcastHello(); }
    }

    // ══════════════════════════════════════════════════════════════════════════
    // IPC Interface
    // ══════════════════════════════════════════════════════════════════════════

    IpcHandler {
        target: "iiLink"
        function pair() { root.openPairing(); }
        function cancelPairing() { root.cancelPairing(); }
        function unpair(id: string) { root.unpairDevice(id); }
        function ping() { root.pingPhone(); }
        function ring() { root.ringPhone(); }
        function sendFile(path: string) { root.sendFile("", path); }
        function status(): string {
            return JSON.stringify({
                installed: root.helperInstalled,
                running: root.helperRunning,
                ready: root.helperReady,
                port: root.readyPort,
                hostName: root.hostName,
                fingerprint: root.fingerprint,
                pairedPeers: root.pairedPeers.length,
                connected: root.connectedDevices.map(d => ({
                    id: d.id, name: d.name, model: d.model, addr: d.addr,
                    usb: IiLinkUsbService.hasUsbFor(d.model, d.name)
                })),
                pcPeers: root.pcPeers.length,
                pcConnected: root.pcConnectedIds.length,
                tailscaleRoute: TailscaleService.connected ? TailscaleService.selfNode?.ip ?? "" : ""
            });
        }
    }
}
