#!/usr/bin/env python3
"""校验 .shortcut 每个变量引用 UUID 存在且指向前置动作。"""
import plistlib, sys
path = sys.argv[1] if len(sys.argv) > 1 else "JiZhang/unsigned.shortcut"
d = plistlib.load(open(path, "rb"))
acts = d["WFWorkflowActions"]
seen, refs = {}, []
def walk(o):
    if isinstance(o, dict):
        if o.get("Type") == "ActionOutput" and "OutputUUID" in o:
            refs.append((o["OutputUUID"], o.get("OutputName")))
        for v in o.values(): walk(v)
    elif isinstance(o, list):
        for v in o: walk(v)
for i, a in enumerate(acts):
    p = a["WFWorkflowActionParameters"]
    before = len(refs); walk(p)
    for uuid_, name in refs[before:]:
        assert uuid_ in seen, f"动作{i} 引用不存在/非前置 UUID {uuid_} ({name})"
    seen[p["UUID"]] = a["WFWorkflowActionIdentifier"]
# 链完整性: extract/urlencode/openurl 必须有输入, gettext 必须内嵌
keys = [set(a["WFWorkflowActionParameters"]) for a in acts]
assert "WFImage" in keys[1], "extract 缺 WFImage"
assert "WFInput" in keys[2] and acts[2]["WFWorkflowActionParameters"].get("WFEncodeMode") == "Encode"
assert "WFInput" in keys[4], "openurl 缺 WFInput"
print(f"OK {path}: {len(acts)} 动作, {len(refs)} 引用全部指向前置动作")
for uuid_, name in refs: print(" ", name, "->", seen[uuid_])
