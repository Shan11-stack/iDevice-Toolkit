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
# 链完整性: 截屏->AppIntent image 预填, kind/category 留空弹窗, 无 text/金额参数, 通知有正文
keys = [set(a["WFWorkflowActionParameters"]) for a in acts]
assert acts[0]["WFWorkflowActionIdentifier"] == "is.workflow.actions.takescreenshot"
intent = next(a for a in acts if "RecognizeEntryIntentV2" in a["WFWorkflowActionIdentifier"])
ik = set(intent["WFWorkflowActionParameters"])
assert "image" in ik and "prices" in ik and "text" not in ik, "AppIntent 应预填 image+prices"
assert "kind" not in ik and "category" not in ik, "kind/category 应留空弹窗"
assert any("extracttext" in a["WFWorkflowActionIdentifier"] for a in acts), "应有提取文本抓候选"
assert "WFNotificationActionBody" in keys[-1], "通知缺正文"
print(f"OK {path}: {len(acts)} 动作, {len(refs)} 引用全部指向前置动作")
for uuid_, name in refs: print(" ", name, "->", seen[uuid_])
