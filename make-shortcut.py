#!/usr/bin/env python3
"""生成探索记账快捷指令 v1.3：
截屏 -> 提取图像中的文本 -> 去逗号 -> 正则抓数字候选 -> # 合并
     -> 探索记账识别(AppIntent image=截屏 + prices=候选, App内OCR优先, 候选兜底)
     -> 显示通知(记账成功)
学竞品方法：指令侧系统 OCR 抓金额候选，不只靠 App 内 OCR。弹窗只选消费/收入/还款+分类。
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

u_shot, u_ocr, u_rep, u_match, u_comb, u_intent, u_note = [U() for _ in range(7)]
actions = [
    {"WFWorkflowActionIdentifier": "is.workflow.actions.takescreenshot",
     "WFWorkflowActionParameters": {"UUID": u_shot}},
    {"WFWorkflowActionIdentifier": "is.workflow.actions.extracttextfromimage",
     "WFWorkflowActionParameters": {"UUID": u_ocr, "WFImage": att(u_shot, "截屏")}},
    {"WFWorkflowActionIdentifier": "is.workflow.actions.text.replace",
     "WFWorkflowActionParameters": {"UUID": u_rep, "WFReplaceTextFind": ",",
         "WFInput": token_string(u_ocr, "图像中的文本")}},
    {"WFWorkflowActionIdentifier": "is.workflow.actions.text.match",
     "WFWorkflowActionParameters": {"UUID": u_match, "WFMatchTextCaseSensitive": False,
         # 抓金额样数字，排除日期/时间/单号长串
         "WFMatchTextPattern": r"(?<![0-9A-Za-z:：])\d{1,6}(\.\d{1,2})?(?![0-9A-Za-z:：年月日时分-])",
         "text": token_string(u_rep, "更新后的文本")}},
    {"WFWorkflowActionIdentifier": "is.workflow.actions.text.combine",
     "WFWorkflowActionParameters": {"UUID": u_comb, "WFTextSeparator": "Custom",
         "WFTextCustomSeparator": "#", "text": att(u_match, "匹配")}},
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
         "image": att(u_shot, "Screenshot"),
         "prices": token_string(u_comb, "已结合的文本"),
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
