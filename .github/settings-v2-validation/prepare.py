"""Stage synthetic screenshot support and an iPhone-only test project."""
import json
import os
import pathlib
import sys

root = pathlib.Path.cwd()
edition = sys.argv[1]
dump = pathlib.Path(sys.argv[2])
spec = pathlib.Path(sys.argv[3])
project = json.loads(dump.read_text())
project.pop("include", None)
targets = {"Persona", "PersonaWidgets", "PersonaNotify", "PersonaUITests", "PersonaTests"}
if edition == "before":
    targets.remove("PersonaTests")
project["targets"] = {key: value for key, value in project["targets"].items() if key in targets}
project["targets"]["PersonaUITests"]["sources"] = [
    {"path": "PersonaUITests/UITestStyle.swift"},
    {"path": "PersonaUITests/SettingsV2Screenshots.swift"},
]
project["schemes"] = {"Persona": project["schemes"]["Persona"]}
scheme = project["schemes"]["Persona"]
if edition == "before":
    scheme["build"]["targets"].pop("PersonaTests")
    scheme["test"]["targets"].remove("PersonaTests")
else:
    unit_tests = (
        "FakeHub", "SettingsV2RegistryTests", "SettingsV2RepositoriesSkillsPresentationTests",
        "SettingsNavigationTests", "SettingsRegistryTests", "WebPublishingUITests",
        "LabsSettingsTests", "TokenRatchetTests",
    )
    project["targets"]["PersonaTests"]["sources"] = [
        {"path": f"PersonaTests/{name}.swift"} for name in unit_tests
    ]
spec.write_text(json.dumps(project))

mock = root / "scripts/mock/mock_hub.py"
code = mock.read_text()
marker = '    if machine_alerts.ON and not space:'
assert code.count(marker) == 1
code = code.replace(marker, '    out["settings_v2"] = True\n' + marker)
marker = 'class H(BaseHTTPRequestHandler):'
start = code.index(marker)
point = code.index('    def do_GET(self):\n', start) + len('    def do_GET(self):\n')
handler = '''        look = re.fullmatch(r"/mock/settings-v2-appearance\\?theme=(light|dark)", self.path)
        if look:
            subprocess.run(["xcrun", "simctl", "ui", os.environ["SETTINGS_SIM"], "appearance", look[1]],
                           check=True, timeout=30)
            return self.send_json({"appearance": look[1]})
        shot = re.fullmatch(r"/mock/settings-v2-image\\?name=((?:light|dark)-(?:home|models|appearance|agents))", self.path)
        if shot:
            path = os.path.join(os.environ["SETTINGS_SHOTS"], shot[1] + ".png")
            subprocess.run(["xcrun", "simctl", "io", os.environ["SETTINGS_SIM"], "screenshot", path],
                           check=True, timeout=30)
            return self.send_json({"captured": True})
'''
mock.write_text(code[:point] + handler + code[point:])

if os.environ.get("USE_COMPILER_WORKAROUNDS") != "1":
    sys.exit(0)

# Both source revisions have the same pre-existing Swift 6.2 solver failure in the widget.
# Split the expressions in this throwaway workspace so the iPhone Settings checks can run.
widget = root / "apple/Shared/HomeWidgets/HomeAttention.swift"
source = widget.read_text()
old = """        let todoRows = (todos?.items ?? []).map { item in
            var item = item
            item.overdue = item.overdue || (item.dueBy ?? item.due ?? .infinity) < time
            return item
        }.filter { item in
            guard !item.overdue, let due = item.dueBy ?? item.due else { return true }
            return calendar.isDate(Date(timeIntervalSince1970: due), inSameDayAs: now)
        }.sorted { ($0.dueBy ?? $0.due ?? .infinity, $0.id) < ($1.dueBy ?? $1.due ?? .infinity, $1.id) }
"""
new = """        let items: [HomeSnapshot.Todo] = todos?.items ?? []
        let marked = items.map { item in
            var item = item
            let deadline: Double = item.dueBy ?? item.due ?? .infinity
            item.overdue = item.overdue || deadline < time
            return item
        }
        let visible = marked.filter { item in
            guard !item.overdue, let due = item.dueBy ?? item.due else { return true }
            return calendar.isDate(Date(timeIntervalSince1970: due), inSameDayAs: now)
        }
        let todoRows = visible.sorted { first, second in
            let firstDue: Double = first.dueBy ?? first.due ?? .infinity
            let secondDue: Double = second.dueBy ?? second.due ?? .infinity
            return (firstDue, first.id) < (secondDue, second.id)
        }
"""
assert source.count(old) == 1
source = source.replace(old, new)
old = """        let l0 = messages.filter(\\.urgent).map(Row.inbox) + waiting.map(Row.agent)
            + messages.filter { !$0.urgent }.map(Row.inbox) + overdue.map(Row.todo) + close.map { .event($0, source: source) }
        let l1 = done.map(Row.agent) + todoRows.filter { !$0.overdue }.map(Row.todo) + (next.map { [.event($0, source: source)] } ?? [])
"""
new = """        var l0 = messages.filter(\\.urgent).map(Row.inbox)
        l0.append(contentsOf: waiting.map(Row.agent))
        l0.append(contentsOf: messages.filter { !$0.urgent }.map(Row.inbox))
        l0.append(contentsOf: overdue.map(Row.todo))
        l0.append(contentsOf: close.map { .event($0, source: source) })
        var l1 = done.map(Row.agent)
        l1.append(contentsOf: todoRows.filter { !$0.overdue }.map(Row.todo))
        if let next { l1.append(.event(next, source: source)) }
"""
assert source.count(old) == 1
widget.write_text(source.replace(old, new))

# Make the failed-row action explicit in the other baseline expression that blocked Swift 6.2.
today = root / "apple/Persona/Views/Assistant/Tasks/TodayCard.swift"
source = today.read_text()
old = """        let failed = (today.failed ?? []).map { f in
            Row(kind: .failed, id: f.id, title: f.title, detail: DigestFailed.line(f), at: f.at,
                run: f.kind == "task" ? .open(f.id) : f.kind == "routine" && routines ? .routines : nil)
        }
"""
new = """        let failed: [Row] = (today.failed ?? []).map { f in
            let action: Run?
            switch f.kind {
            case "task": action = .open(f.id)
            case "routine" where routines: action = .routines
            default: action = nil
            }
            return Row(kind: .failed, id: f.id, title: f.title, detail: DigestFailed.line(f), at: f.at, run: action)
        }
"""
assert source.count(old) == 1
today.write_text(source.replace(old, new))
