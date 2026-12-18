pragma ComponentBehavior: Bound

import QtQuick
import QtWayland.Compositor
import QtWayland.Compositor.XdgShell
import Quickshell
import Quickshell.Io

// Give scrcpy its own Wayland display. The shell surface forwards pointer and
// keyboard input in the client's coordinates, even when scaled or rotated.
Item {
    id: root
    clip: true

    required property QtObject hostWindow
    readonly property bool ready: video.surface?.hasContent ?? false
    property string lastError: ""
    signal ended(string message)

    function start(serial) {
        client.command = ["bash", Quickshell.shellPath("scripts/iiLink/mirror.sh"), serial];
        client.running = true;
    }

    function focusPhone() {
        video.takeFocus();
    }

    WaylandCompositor {
        id: compositor
        socketName: "ii-mirror-" + Quickshell.processId + "-" + Date.now()

        WaylandOutput {
            id: output
            window: root.hostWindow
            sizeFollowsWindow: true
        }

        XdgShell {
            onToplevelCreated: (toplevel, surface) => {
                if (Number(surface.surface.client.processId) === client.processId)
                    video.shellSurface = surface;
            }
        }
    }

    ShellSurfaceItem {
        id: video
        output: output
        anchors.centerIn: parent
        scale: width > 0 && height > 0 ? Math.min(root.width / width, root.height / height) : 1
        focusOnClick: true
    }

    onReadyChanged: if (ready) focusPhone()

    Process {
        id: client
        environment: ({
            WAYLAND_DISPLAY: compositor.socketName,
            SDL_VIDEODRIVER: "wayland",
            SDL_VIDEO_DRIVER: "wayland",
            SDL_VIDEO_WAYLAND_ALLOW_LIBDECOR: "0"
        })
        stderr: SplitParser {
            onRead: line => {
                if (line.includes("ERROR:") || line.includes("error:"))
                    root.lastError = line.trim();
            }
        }
        onExited: (code, status) => root.ended(code === 0 ? "" : root.lastError)
    }
}
