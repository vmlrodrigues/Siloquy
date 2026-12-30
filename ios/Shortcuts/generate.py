"""Generate only the generic workflow. Signing is a separate, explicit step."""
import plistlib
from pathlib import Path

bundle = "com.victorrodrigues.siloquy.ios"
intent = "ToggleBackgroundDictationIntent"
output_id = "26B4D200-A075-49E0-BBD1-E8709643ADBC"
group = "C802560A-FFC4-4F16-AFA8-EA92305EAF85"
output = dict(WFSerializationType="WFTextTokenAttachment",
              Value=dict(Type="ActionOutput", OutputUUID=output_id, OutputName="Dictation"))
# App Intent string parameters require a text token, even for a single variable.
# A bare WFTextTokenAttachment imports as an empty field and asks for typing.
dictation = dict(WFSerializationType="WFTextTokenString",
                 Value={"string": "\ufffc", "attachmentsByRange": {"{0, 1}": output["Value"]}})


def action(identifier, **params):
    return dict(WFWorkflowActionIdentifier=identifier, WFWorkflowActionParameters=params)


workflow = dict(
    WFWorkflowName="Dictate with Siloquy",
    WFWorkflowIcon=dict(WFWorkflowIconGlyphNumber=59780, WFWorkflowIconStartColor=4271458815),
    WFWorkflowTypes=[],
    WFWorkflowInputContentItemClasses=[],
    WFWorkflowImportQuestions=[],
    WFWorkflowMinimumClientVersion=900,
    WFWorkflowMinimumClientVersionString="900",
    WFWorkflowActions=[
        action(f"{bundle}.{intent}", UUID=output_id, CustomOutputName="Dictation",
               AppIntentDescriptor=dict(BundleIdentifier=bundle, AppIntentIdentifier=intent, Name="Siloquy")),
        action("is.workflow.actions.conditional", GroupingIdentifier=group, WFControlFlowMode=0,
               WFCondition=100, WFInput=dict(Type="Variable", Variable=output)),
        action("is.workflow.actions.setclipboard", WFInput=output, WFLocalOnly=True),
        action(f"{bundle}.ConfirmDictationCopyIntent", dictation=dictation,
               AppIntentDescriptor=dict(BundleIdentifier=bundle, AppIntentIdentifier="ConfirmDictationCopyIntent",
                                        Name="Siloquy")),
        action("is.workflow.actions.conditional", GroupingIdentifier=group, WFControlFlowMode=2),
        action("is.workflow.actions.nothing")
    ])

if __name__ == "__main__":
    scratch = Path(__file__).resolve().parents[1] / "build" / "Unsigned"
    scratch.mkdir(exist_ok=True, parents=True)
    (scratch / "Dictate with Siloquy.shortcut").write_bytes(plistlib.dumps(workflow, fmt=plistlib.FMT_BINARY))
