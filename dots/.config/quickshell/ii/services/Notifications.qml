pragma Singleton
pragma ComponentBehavior: Bound

import qs.modules.common
import qs
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Notifications

/**
 * Provides extra features not in Quickshell.Services.Notifications:
 *  - Persistent storage
 *  - Popup notifications, with timeout
 *  - Notification groups by app
 */
Singleton {
	id: root
    component Notif: QtObject {
        id: wrapper
        required property int notificationId // Could just be `id` but it conflicts with the default prop in QtObject
        property Notification notification
        property string externalId: ""
        property string externalSource: ""
        property string appMaterialIcon: ""
        property list<var> actions: notification?.actions.map((action) => ({
            "identifier": action.identifier,
            "text": action.text,
            "reply": false,
            "hint": "",
        })) ?? []
        property bool popup: false
        property bool isTransient: notification?.hints.transient ?? false
        property string appIcon: notification?.appIcon ?? ""
        property string appName: notification?.appName ?? ""
        property string body: notification?.body ?? ""
        property string image: notification?.image ?? ""
        property string summary: notification?.summary ?? ""
        property double time
        property string urgency: notification?.urgency.toString() ?? "normal"
        property Timer timer

        onNotificationChanged: {
            if (notification === null) {
                root.discardNotification(notificationId);
            }
        }
    }

    function notifToJSON(notif) {
        return {
            "notificationId": notif.notificationId,
            "actions": notif.actions,
            "appIcon": notif.appIcon,
            "appName": notif.appName,
            "body": notif.body,
            "image": notif.image,
            "summary": notif.summary,
            "time": notif.time,
            "urgency": notif.urgency,
        }
    }
    function notifToString(notif) {
        return JSON.stringify(notifToJSON(notif), null, 2);
    }

    component NotifTimer: Timer {
        required property int notificationId
        interval: 7000
        running: true
        onTriggered: () => {
            const index = root.list.findIndex((notif) => notif.notificationId === notificationId);
            const notifObject = index !== -1 ? root.list[index] : null;
            if (!notifObject || root.replyActiveNotificationId === notificationId) {
                destroy();
                return;
            }
            print("[Notifications] Notification timer triggered for ID: " + notificationId + ", transient: " + notifObject?.isTransient);
            if (notifObject.isTransient) root.discardNotification(notificationId);
            else root.timeoutNotification(notificationId);
            destroy()
        }
    }

    property bool silent: true
    property int unread: 0
    property var filePath: Directories.notificationsPath
    property list<Notif> list: []
    property var popupList: list.filter((notif) => notif.popup);
    property bool popupInhibited: (GlobalStates?.sidebarRightOpen ?? false) || silent
    property var latestTimeForApp: ({})
    property int _nextExternalId: -1
    property var _externalHandlers: ({})
    property int replyActiveNotificationId: -1
    readonly property bool replyActive: replyActiveNotificationId !== -1
    Component {
        id: notifComponent
        Notif {}
    }
    Component {
        id: notifTimerComponent
        NotifTimer {}
    }

    function stringifyList(list) {
        return JSON.stringify(list.filter((notif) => !notif.externalId).map((notif) => notifToJSON(notif)), null, 2);
    }
    
    onListChanged: {
        // Update latest time for each app
        root.list.forEach((notif) => {
            if (!root.latestTimeForApp[notif.appName] || notif.time > root.latestTimeForApp[notif.appName]) {
                root.latestTimeForApp[notif.appName] = Math.max(root.latestTimeForApp[notif.appName] || 0, notif.time);
            }
        });
        // Remove apps that no longer have notifications
        Object.keys(root.latestTimeForApp).forEach((appName) => {
            if (!root.list.some((notif) => notif.appName === appName)) {
                delete root.latestTimeForApp[appName];
            }
        });
    }

    function appNameListForGroups(groups) {
        return Object.keys(groups).sort((a, b) => {
            // Sort by time, descending
            return groups[b].time - groups[a].time;
        });
    }

    function groupsForList(list) {
        const groups = {};
        list.forEach((notif) => {
            if (!groups[notif.appName]) {
                groups[notif.appName] = {
                    appName: notif.appName,
                    appIcon: notif.appIcon,
                    appMaterialIcon: notif.appMaterialIcon ?? "",
                    notifications: [],
                    time: 0
                };
            }
            if (!groups[notif.appName].appMaterialIcon && notif.appMaterialIcon) {
                groups[notif.appName].appMaterialIcon = notif.appMaterialIcon;
            }
            groups[notif.appName].notifications.push(notif);
            // Always set to the latest time in the group
            groups[notif.appName].time = latestTimeForApp[notif.appName] || notif.time;
        });
        return groups;
    }

    property var groupsByAppName: groupsForList(root.list)
    property var popupGroupsByAppName: groupsForList(root.popupList)
    property list<string> appNameList: appNameListForGroups(root.groupsByAppName)
    property list<string> popupAppNameList: appNameListForGroups(root.popupGroupsByAppName)

    // Quickshell's notification IDs starts at 1 on each run, while saved notifications
    // can already contain higher IDs. This is for avoiding id collisions
    property int idOffset
    signal initDone();
    signal notify(notification: var);
    signal discard(id: int);
    signal discardAll();
    signal timeout(id: var);

	NotificationServer {
        id: notifServer
        // actionIconsSupported: true
        actionsSupported: true
        bodyHyperlinksSupported: true
        bodyImagesSupported: true
        bodyMarkupSupported: true
        bodySupported: true
        imageSupported: true
        keepOnReload: false
        persistenceSupported: true

        onNotification: (notification) => {
            notification.tracked = true
            const newNotifObject = notifComponent.createObject(root, {
                "notificationId": notification.id + root.idOffset,
                "notification": notification,
                "time": Date.now(),
            });
			root.list = [...root.list, newNotifObject];

            // Popup
            const isBatteryWarning = notification.appName.toLowerCase().includes("power") || notification.summary.toLowerCase().includes("battery");
            if (!root.popupInhibited || isBatteryWarning) {
                newNotifObject.popup = true;
                if (notification.expireTimeout != 0) {
                    newNotifObject.timer = notifTimerComponent.createObject(root, {
                        "notificationId": newNotifObject.notificationId,
                        "interval": notification.expireTimeout < 0 ? (Config?.options.notifications.timeout ?? 7000) : notification.expireTimeout,
                    });
                }
                root.unread++;
            }
            root.notify(newNotifObject);
            // console.log(notifToString(newNotifObject));
            notifFileView.setText(stringifyList(root.list));
        }
    }

    function setReplyActive(id, active) {
        if (active) {
            root.replyActiveNotificationId = id;
            cancelTimeout(id);
            return;
        }
        if (root.replyActiveNotificationId !== id && id !== -1) return;
        const prev = root.replyActiveNotificationId;
        root.replyActiveNotificationId = -1;
        if (prev !== -1) {
            const index = root.list.findIndex((notif) => notif.notificationId === prev);
            const notif = index !== -1 ? root.list[index] : null;
            if (notif && notif.popup && !notif.timer) {
                notif.timer = notifTimerComponent.createObject(root, {
                    "notificationId": notif.notificationId,
                    "interval": Config?.options.notifications.timeout ?? 7000,
                });
            }
        }
    }

    function _attachPopupTimer(notifObject, timeoutMs) {
        if (notifObject.timer) {
            notifObject.timer.stop();
            notifObject.timer.destroy();
            notifObject.timer = null;
        }
        if (timeoutMs === 0) return;
        notifObject.timer = notifTimerComponent.createObject(root, {
            "notificationId": notifObject.notificationId,
            "interval": timeoutMs > 0 ? timeoutMs : (Config?.options.notifications.timeout ?? 7000),
        });
    }

    function _upsertExternalEntry(spec, batchMode) {
        const extId = String(spec?.externalId ?? "");
        if (!extId) return null;

        root._externalHandlers[extId] = {
            onAction: spec.onAction ?? null,
            onDismiss: spec.onDismiss ?? null,
        };

        const showPopup = !!(spec.popup) && !root.popupInhibited;
        const existingIndex = root.list.findIndex((notif) => notif.externalId === extId);
        if (existingIndex !== -1) {
            const existing = root.list[existingIndex];
            existing.externalSource = String(spec.externalSource ?? "");
            existing.appMaterialIcon = String(spec.appMaterialIcon ?? "");
            existing.appIcon = String(spec.appIcon ?? "");
            existing.appName = String(spec.appName ?? "");
            existing.summary = String(spec.summary ?? "");
            existing.body = String(spec.body ?? "");
            existing.image = String(spec.image ?? "");
            existing.time = Number(spec.time ?? Date.now());
            existing.urgency = String(spec.urgency ?? "normal");
            existing.isTransient = !!(spec.isTransient);
            existing.actions = spec.actions ?? [];
            if (showPopup) {
                if (!existing.popup) root.unread++;
                existing.popup = true;
                _attachPopupTimer(existing, spec.expireTimeout ?? -1);
            }
            if (!batchMode) root.triggerListChange();
            return existing;
        }

        const notifId = root._nextExternalId--;
        const newNotifObject = notifComponent.createObject(root, {
            "notificationId": notifId,
            "externalId": extId,
            "externalSource": String(spec.externalSource ?? ""),
            "appMaterialIcon": String(spec.appMaterialIcon ?? ""),
            "appIcon": String(spec.appIcon ?? ""),
            "appName": String(spec.appName ?? ""),
            "summary": String(spec.summary ?? ""),
            "body": String(spec.body ?? ""),
            "image": String(spec.image ?? ""),
            "time": Number(spec.time ?? Date.now()),
            "urgency": String(spec.urgency ?? "normal"),
            "isTransient": !!(spec.isTransient),
            "actions": spec.actions ?? [],
        });

        if (showPopup) {
            newNotifObject.popup = true;
            _attachPopupTimer(newNotifObject, spec.expireTimeout ?? -1);
            root.unread++;
        }

        root.list = [...root.list, newNotifObject];
        root.notify(newNotifObject);
        return newNotifObject;
    }

    function upsertExternal(spec) {
        return _upsertExternalEntry(spec, false);
    }

    function removeExternal(externalId) {
        if (!externalId) return;
        const idx = root.list.findIndex((notif) => notif.externalId === externalId);
        delete root._externalHandlers[externalId];
        if (idx === -1) return;
        const removed = root.list[idx];
        const removedId = removed.notificationId;
        if (root.replyActiveNotificationId === removedId) {
            root.replyActiveNotificationId = -1;
        }
        if (removed.timer) {
            removed.timer.stop();
            removed.timer.destroy();
            removed.timer = null;
        }
        root.list.splice(idx, 1);
        triggerListChange();
        root.discard(removedId);
    }

    function clearExternalSource(externalSource) {
        if (!externalSource) return;
        let changed = false;
        const kept = [];
        const removedIds = [];
        for (let i = 0; i < root.list.length; ++i) {
            const notif = root.list[i];
            if (notif.externalSource === externalSource) {
                changed = true;
                delete root._externalHandlers[notif.externalId];
                if (root.replyActiveNotificationId === notif.notificationId) {
                    root.replyActiveNotificationId = -1;
                }
                if (notif.timer) {
                    notif.timer.stop();
                    notif.timer.destroy();
                    notif.timer = null;
                }
                removedIds.push(notif.notificationId);
            } else {
                kept.push(notif);
            }
        }
        if (!changed) return;
        root.list = kept;
        for (let i = 0; i < removedIds.length; ++i) {
            root.discard(removedIds[i]);
        }
    }

    function syncExternalSource(externalSource, specs) {
        const incoming = specs ?? [];
        const incomingIds = {};
        for (let i = 0; i < incoming.length; ++i) {
            const id = String(incoming[i]?.externalId ?? "");
            if (id) incomingIds[id] = true;
        }

        const kept = [];
        const removedIds = [];
        let changed = false;
        for (let i = 0; i < root.list.length; ++i) {
            const notif = root.list[i];
            if (notif.externalSource === externalSource && !incomingIds[notif.externalId]) {
                changed = true;
                delete root._externalHandlers[notif.externalId];
                if (root.replyActiveNotificationId === notif.notificationId) {
                    root.replyActiveNotificationId = -1;
                }
                if (notif.timer) {
                    notif.timer.stop();
                    notif.timer.destroy();
                    notif.timer = null;
                }
                removedIds.push(notif.notificationId);
            } else {
                kept.push(notif);
            }
        }
        if (changed) root.list = kept;
        for (let i = 0; i < removedIds.length; ++i) {
            root.discard(removedIds[i]);
        }
        for (let i = 0; i < incoming.length; ++i) {
            _upsertExternalEntry(incoming[i], true);
        }
        if (incoming.length > 0) root.triggerListChange();
    }

    function markAllRead() {
        root.unread = 0;
    }

    function discardNotification(id) {
        console.log("[Notifications] Discarding notification with ID: " + id);
        const index = root.list.findIndex((notif) => notif.notificationId === id);
        const notifServerIndex = notifServer.trackedNotifications.values.findIndex((notif) => notif.id + root.idOffset === id);
        if (root.replyActiveNotificationId === id) {
            root.replyActiveNotificationId = -1;
        }
        if (index !== -1) {
            const removed = root.list[index];
            const extId = removed?.externalId ?? "";
            if (removed?.timer) {
                removed.timer.stop();
                removed.timer.destroy();
                removed.timer = null;
            }
            root.list.splice(index, 1);
            notifFileView.setText(stringifyList(root.list));
            triggerListChange()
            if (extId) {
                const handler = root._externalHandlers[extId];
                delete root._externalHandlers[extId];
                if (handler?.onDismiss) handler.onDismiss();
            }
        }
        if (notifServerIndex !== -1) {
            notifServer.trackedNotifications.values[notifServerIndex].dismiss()
        }
        root.discard(id); // Emit signal
    }

    function discardAllNotifications() {
        const externalDismissCallbacks = [];
        for (let i = 0; i < root.list.length; ++i) {
            const n = root.list[i];
            if (n?.timer) {
                n.timer.stop();
                n.timer.destroy();
                n.timer = null;
            }
            if (n?.externalId) {
                const handler = root._externalHandlers[n.externalId];
                delete root._externalHandlers[n.externalId];
                if (handler?.onDismiss) externalDismissCallbacks.push(handler.onDismiss);
            }
        }
        root.replyActiveNotificationId = -1;
        root.list = []
        triggerListChange()
        notifFileView.setText(stringifyList(root.list));
        notifServer.trackedNotifications.values.forEach((notif) => {
            notif.dismiss()
        })
        for (let i = 0; i < externalDismissCallbacks.length; ++i) {
            externalDismissCallbacks[i]();
        }
        root.discardAll();
    }

    function cancelTimeout(id) {
        const index = root.list.findIndex((notif) => notif.notificationId === id);
        if (index !== -1 && root.list[index]?.timer)
            root.list[index].timer.stop();
    }

    function timeoutNotification(id) {
        if (root.replyActiveNotificationId === id) return;
        const index = root.list.findIndex((notif) => notif.notificationId === id);
        if (index !== -1 && root.list[index] != null)
            root.list[index].popup = false;
        root.timeout(id);
    }

    function timeoutAll() {
        root.popupList.forEach((notif) => {
            if (root.replyActiveNotificationId !== notif.notificationId) {
                root.timeout(notif.notificationId);
            }
        })
        root.popupList.forEach((notif) => {
            if (root.replyActiveNotificationId !== notif.notificationId) {
                notif.popup = false;
            }
        });
    }

    function attemptInvokeAction(id, notifIdentifier, replyText) {
        console.log("[Notifications] Attempting to invoke action with identifier: " + notifIdentifier + " for notification ID: " + id);
        const notifObj = root.list.find((notif) => notif.notificationId === id);
        if (notifObj && notifObj.externalId) {
            if (root.replyActiveNotificationId === id) {
                root.replyActiveNotificationId = -1;
            }
            const handler = root._externalHandlers[notifObj.externalId];
            if (handler?.onAction) {
                handler.onAction(notifIdentifier, replyText ?? "");
            }
            // Remove cleanly from desktop without sending a conflicting "dismiss" after action/reply
            root.removeExternal(notifObj.externalId);
            return;
        }
        const notifServerIndex = notifServer.trackedNotifications.values.findIndex((notif) => notif.id + root.idOffset === id);
        console.log("Notification server index: " + notifServerIndex);
        if (notifServerIndex !== -1) {
            const notifServerNotif = notifServer.trackedNotifications.values[notifServerIndex];
            const action = notifServerNotif.actions.find((action) => action.identifier === notifIdentifier);
            // console.log("Action found: " + JSON.stringify(action));
            action.invoke()
        } 
        else {
            console.log("Notification not found in server: " + id)
        }
        root.discardNotification(id);
    }

    function triggerListChange() {
        root.list = root.list.slice(0)
    }

    function refresh() {
        notifFileView.reload()
    }

    Component.onCompleted: {
        refresh()
    }

    FileView {
        id: notifFileView
        path: Qt.resolvedUrl(filePath)
        onLoaded: {
            const fileContents = notifFileView.text()
            root.list = JSON.parse(fileContents).map((notif) => {
                return notifComponent.createObject(root, {
                    "notificationId": notif.notificationId,
                    "actions": [], // Notification actions are meaningless if they're not tracked by the server or the sender is dead
                    "appIcon": notif.appIcon,
                    "appName": notif.appName,
                    "body": notif.body,
                    "image": notif.image,
                    "summary": notif.summary,
                    "time": notif.time,
                    "urgency": notif.urgency,
                });
            });
            // Find largest notificationId
            let maxId = 0
            root.list.forEach((notif) => {
                maxId = Math.max(maxId, notif.notificationId)
            })

            console.log("[Notifications] File loaded")
            root.idOffset = maxId
            root.initDone()
        }
        onLoadFailed: (error) => {
            if(error == FileViewError.FileNotFound) {
                console.log("[Notifications] File not found, creating new file.")
                root.list = []
                notifFileView.setText(stringifyList(root.list));
            } else {
                console.log("[Notifications] Error loading file: " + error)
            }
        }
    }
}
