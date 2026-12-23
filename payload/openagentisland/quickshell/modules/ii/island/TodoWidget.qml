pragma ComponentBehavior: Bound
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

// Obsidian-style markdown todo widget for the Widgets tab: reads
// RiceSettings.todoPath (default ~/Documents/todo.md), shows every section
// with wrapped, readable task rows. Checkboxes toggle lines in place (the
// frontmatter / headings / notes stay byte-identical). Edits made in Obsidian
// show up live via FileView watching.
Item {
    id: pane

    readonly property string todoPath: RiceSettings.todoPath !== ""
        ? RiceSettings.todoPath
        : ((Quickshell.env("HOME") || "") + "/Documents/todo.md")

    property var sections: []          // [{ title, tasks: [{ line, text, done, note }] }]
    property string errorText: ""
    property string newTask: ""

    function parse() {
        const raw = todoFile.text();
        if (raw.length === 0)
            return;
        const lines = raw.split("\n");
        const out = [];
        let section = null;
        let inFront = false;
        for (let i = 0; i < lines.length; i++) {
            const line = lines[i];
            if (i === 0 && line.trim() === "---") {
                inFront = true;
                continue;
            }
            if (inFront) {
                if (line.trim() === "---")
                    inFront = false;
                continue;
            }
            const heading = /^#{1,6}\s+(.*)$/.exec(line);
            if (heading) {
                section = { "title": heading[1].trim(), "tasks": [] };
                out.push(section);
                continue;
            }
            const task = /^(\s*)- \[( |x|X)\]\s?(.*)$/.exec(line);
            if (task) {
                if (!section) {
                    section = { "title": "Tasks", "tasks": [] };
                    out.push(section);
                }
                // attach the immediately following indented continuation
                // lines (the `*Due: …*` line and nested bullets) as a note
                const note = [];
                let j = i + 1;
                while (j < lines.length) {
                    const next = lines[j];
                    if (/^\s+\S/.test(next) && !/^\s*- \[/.test(next)) {
                        note.push(next.trim());
                        j++;
                    } else {
                        break;
                    }
                }
                section.tasks.push({
                    "line": i,
                    "text": task[3],
                    "done": task[2].toLowerCase() === "x",
                    "note": note.join(" · ")
                });
                i = j - 1;
            }
        }
        pane.sections = out.filter(s => s.tasks.length > 0);
        pane.errorText = "";
    }

    function toggleTask(lineNo) {
        const lines = todoFile.text().split("\n");
        if (lineNo < 0 || lineNo >= lines.length)
            return;
        const line = lines[lineNo];
        const match = /^(\s*)- \[( |x|X)\]/.exec(line);
        if (!match) {
            pane.parse();
            return;
        }
        const done = match[2].toLowerCase() === "x";
        lines[lineNo] = line.replace(/^(\s*)- \[( |x|X)\]/, function (all, indent) {
            return indent + "- [" + (done ? " " : "x") + "]";
        });
        todoFile.setText(lines.join("\n"));
    }

    function deleteTask(lineNo) {
        const lines = todoFile.text().split("\n");
        if (lineNo < 0 || lineNo >= lines.length)
            return;
        lines.splice(lineNo, 1);
        // drop the task's own indented children too (destructive by design)
        while (lineNo < lines.length && /^\s+\S/.test(lines[lineNo]) && !/^\s*- \[/.test(lines[lineNo]))
            lines.splice(lineNo, 1);
        todoFile.setText(lines.join("\n"));
    }

    function addTask() {
        const text = pane.newTask.trim();
        if (!text)
            return;
        let raw = todoFile.text();
        if (raw.length > 0 && !raw.endsWith("\n"))
            raw += "\n";
        raw += "- [ ] " + text + "\n";
        pane.newTask = "";
        todoFile.setText(raw);
    }

    FileView {
        id: todoFile
        path: pane.todoPath
        watchChanges: true
        onTextChanged: pane.parse()
        onLoaded: pane.parse()
        onLoadFailed: (error) => {
            pane.sections = [];
            pane.errorText = error === FileViewError.FileNotFound
                ? "todo file not found — set todoPath in driftwm-rice settings.json"
                : "could not read todo file (" + error + ")";
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 6

        Flickable {
            id: flick
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentHeight: groups.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {
                policy: flick.contentHeight > flick.height ? ScrollBar.AlwaysOn : ScrollBar.AsNeeded
            }

            Column {
                id: groups
                width: flick.width - 8
                spacing: 7

                Repeater {
                    model: pane.sections

                    delegate: Column {
                        id: group
                        required property var modelData
                        width: groups.width
                        spacing: 4

                        StyledText {
                            text: group.modelData.title
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            font.weight: Font.DemiBold
                            font.capitalization: Font.AllUppercase
                            color: IslandStyle.subtextColor
                        }

                        Repeater {
                            model: group.modelData.tasks

                            delegate: Rectangle {
                                id: taskRow
                                required property var modelData
                                width: group.width
                                height: Math.max(30, body.implicitHeight + 10)
                                radius: 8
                                color: taskHover.hovered ? Qt.rgba(1, 1, 1, 0.08) : Qt.rgba(1, 1, 1, 0.045)

                                HoverHandler { id: taskHover }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 6
                                    spacing: 8

                                    Rectangle {
                                        Layout.alignment: Qt.AlignVCenter
                                        implicitWidth: 15
                                        implicitHeight: 15
                                        radius: 4
                                        color: taskRow.modelData.done ? Qt.rgba(0.54, 0.70, 0.97, 0.5) : "transparent"
                                        border.width: 1
                                        border.color: taskRow.modelData.done ? IslandStyle.accent : "#66FFFFFF"

                                        MaterialSymbol {
                                            anchors.centerIn: parent
                                            visible: taskRow.modelData.done
                                            text: "check"
                                            iconSize: 11
                                            color: "#FFFFFF"
                                        }
                                        TapHandler { onTapped: pane.toggleTask(taskRow.modelData.line) }
                                    }

                                    ColumnLayout {
                                        id: body
                                        Layout.fillWidth: true
                                        spacing: 1

                                        StyledText {
                                            Layout.fillWidth: true
                                            text: taskRow.modelData.text
                                            font.pixelSize: Appearance.font.pixelSize.small
                                            color: taskRow.modelData.done ? "#777777" : "#EEEEEE"
                                            wrapMode: Text.WordWrap
                                            font.strikeout: taskRow.modelData.done
                                        }
                                        StyledText {
                                            Layout.fillWidth: true
                                            visible: taskRow.modelData.note !== ""
                                            text: taskRow.modelData.note
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                            color: "#8A8A8A"
                                            wrapMode: Text.WordWrap
                                        }
                                    }

                                    MaterialSymbol {
                                        Layout.alignment: Qt.AlignVCenter
                                        visible: taskHover.hovered
                                        text: "delete"
                                        iconSize: 15
                                        color: taskDeleteHover.containsMouse ? "#FF8A80" : "#999999"
                                        HoverHandler { id: taskDeleteHover }
                                        TapHandler { onTapped: pane.deleteTask(taskRow.modelData.line) }
                                    }
                                }
                            }
                        }
                    }
                }

                StyledText {
                    width: groups.width
                    visible: pane.sections.length === 0 && pane.errorText === ""
                    text: "No open tasks — enjoy the quiet."
                    font.pixelSize: Appearance.font.pixelSize.small
                    color: "#777777"
                }

                StyledText {
                    width: groups.width
                    visible: pane.errorText !== ""
                    text: pane.errorText
                    wrapMode: Text.WordWrap
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: "#E7C56B"
                }
            }
        }

        TextField {
            Layout.fillWidth: true
            implicitHeight: 30
            placeholderText: "Add a task and press Enter"
            placeholderTextColor: "#777777"
            color: "#FFFFFF"
            font.pixelSize: Appearance.font.pixelSize.smaller
            text: pane.newTask
            onTextChanged: pane.newTask = text
            onAccepted: pane.addTask()
            background: Rectangle {
                radius: 8
                color: Qt.rgba(1, 1, 1, 0.05)
                border.width: 1
                border.color: parent.activeFocus ? IslandStyle.accent : "transparent"
            }
        }
    }
}
