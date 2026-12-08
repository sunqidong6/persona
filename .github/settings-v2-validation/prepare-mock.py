import pathlib

root = pathlib.Path.cwd()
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

