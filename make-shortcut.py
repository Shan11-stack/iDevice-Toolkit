#!/usr/bin/env python3
"""生成探索记账快捷指令（新版不进 App）：
截屏 -> 提取图像中的文本 -> 探索记账记一笔(AppIntent,弹窗选消费/收入+分类,后台记账)
     -> 显示通知(记账成功 ¥X 分类)
iOS 14 无 AppIntent，走 App 内手动备用 URL 方案。
"""
import plistlib, uuid

def U(): return str(uuid.uuid4()).upper()
def att(out_uuid, name):
    return {"Value": {"OutputName": name, "OutputUUID": out_uuid, "Type": "ActionOutput"},
            "WFSerializationType": "WFTextTokenAttachment"}
def token_string(out_uuid, name, prefix=""):
    return {"Value": {"string": prefix + "\ufffc",
                      "attachmentsByRange": {"{%d, 1}" % len(prefix):
                          {"OutputName": name, "OutputUUID": out_uuid, "Type": "ActionOutput"}}},
            "WFSerializationType": "WFTextTokenString"}

u_shot, u_text, u_intent, u_note = U(), U(), U(), U()
actions = [
    {"WFWorkflowActionIdentifier": "is.workflow.actions.takescreenshot",
     "WFWorkflowActionParameters": {"UUID": u_shot}},
    {"WFWorkflowActionIdentifier": "is.workflow.actions.extracttextfromimage",
     "WFWorkflowActionParameters": {"UUID": u_text, "WFImage": att(u_shot, "Screenshot")}},
    {"WFWorkflowActionIdentifier": "com.ios.jizhang.RecordEntryIntent",
     "WFWorkflowActionParameters": {
         "UUID": u_intent,
         "AppIntentDescriptor": {
             "AppIntentIdentifier": "RecordEntryIntent",
             "BundleIdentifier": "com.ios.jizhang",
             "Name": "探索记账",
             "TeamIdentifier": "",
         },
         "ShowWhenRun": False,
         # 只给 text；kind/category 不给值，运行时弹窗选（先报识别金额）
         "text": att(u_text, "Text from Image"),
     }},
    {"WFWorkflowActionIdentifier": "is.workflow.actions.notification",
     "WFWorkflowActionParameters": {
         "UUID": u_note,
         "WFNotificationActionTitle": "探索记账",
         "WFNotificationActionBody": token_string(u_intent, "探索记账记一笔"),
         "WFNotificationActionSound": True,
     }},
]
wf = {
    "WFWorkflowActions": actions,
    "WFWorkflowClientRelease": "16.0",
    "WFWorkflowClientVersion": "1128",
    "WFWorkflowHasOutputFallback": False,
    "WFWorkflowHasShortcutInputVariables": False,
    "WFWorkflowIcon": {"WFWorkflowIconGlyphNumber": 61440,
                       "WFWorkflowIconStartColor": 463140863},
    "WFWorkflowImportQuestions": [],
    "WFWorkflowInputContentItemClasses": ["WFStringContentItem"],
    "WFWorkflowMinimumClientVersion": 900,
    "WFWorkflowMinimumClientVersionString": "900",
    "WFWorkflowName": "探索记账",
    "WFWorkflowOutputContentItemClasses": [],
    "WFWorkflowTypes": [],
}
with open("JiZhang/unsigned.shortcut", "wb") as f:
    plistlib.dump(wf, f, fmt=plistlib.FMT_BINARY)
print("written JiZhang/unsigned.shortcut", len(actions), "actions")
