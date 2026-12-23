#!/usr/bin/env python3
"""生成探索记账快捷指令 v1.2（图片直传）：
截屏 -> 探索记账识别(AppIntent image=截屏, App内Vision OCR, 弹窗只选消费/收入/还款+分类)
     -> 显示通知(记账成功)
不走快捷指令「提取图像中的文本」，不弹窗输金额。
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

u_shot, u_intent, u_note = U(), U(), U()
actions = [
    {"WFWorkflowActionIdentifier": "is.workflow.actions.takescreenshot",
     "WFWorkflowActionParameters": {"UUID": u_shot}},
    {"WFWorkflowActionIdentifier": "com.ios.jizhang.RecognizeEntryIntentV2",
     "WFWorkflowActionParameters": {
         "UUID": u_intent,
         "AppIntentDescriptor": {
             "AppIntentIdentifier": "RecognizeEntryIntentV2",
             "BundleIdentifier": "com.ios.jizhang",
             "Name": "探索记账",
             "TeamIdentifier": "",
         },
         "ShowWhenRun": False,
         # image 预填截屏结果；kind/category 不给值，运行时弹窗选
         "image": att(u_shot, "Screenshot"),
     }},
    {"WFWorkflowActionIdentifier": "is.workflow.actions.notification",
     "WFWorkflowActionParameters": {
         "UUID": u_note,
         "WFNotificationActionTitle": "探索记账",
         "WFNotificationActionBody": token_string(u_intent, "探索记账识别"),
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
    "WFWorkflowInputContentItemClasses": ["WFImageContentItem"],
    "WFWorkflowMinimumClientVersion": 900,
    "WFWorkflowMinimumClientVersionString": "900",
    "WFWorkflowName": "探索记账",
    "WFWorkflowOutputContentItemClasses": [],
    "WFWorkflowTypes": [],
}
with open("JiZhang/unsigned.shortcut", "wb") as f:
    plistlib.dump(wf, f, fmt=plistlib.FMT_BINARY)
print("written JiZhang/unsigned.shortcut", len(actions), "actions")
