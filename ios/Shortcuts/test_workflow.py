"""Check the unsigned workflow shape before sending its generic actions to Apple."""
import plistlib
import unittest

from generate import workflow


class WorkflowTests(unittest.TestCase):
    def setUp(self):
        binary = plistlib.dumps(workflow, fmt=plistlib.FMT_BINARY)
        self.actions = plistlib.loads(binary)["WFWorkflowActions"]
        self.params = [a["WFWorkflowActionParameters"] for a in self.actions]

    def test_copy_and_confirmation_are_in_the_same_conditional(self):
        bundle = "com.victorrodrigues.siloquy.ios"
        self.assertEqual([a["WFWorkflowActionIdentifier"] for a in self.actions], [
            bundle + ".ToggleBackgroundDictationIntent",
            "is.workflow.actions.conditional",
            "is.workflow.actions.setclipboard",
            bundle + ".ConfirmDictationCopyIntent",
            "is.workflow.actions.conditional",
            "is.workflow.actions.nothing",
        ])
        start, condition, copy, confirm, end, _ = self.params
        for params in (start, confirm):
            self.assertEqual(params["AppIntentDescriptor"]["BundleIdentifier"], bundle)
        self.assertEqual(condition["GroupingIdentifier"], end["GroupingIdentifier"])
        self.assertEqual((condition["WFControlFlowMode"], end["WFControlFlowMode"]), (0, 2))
        self.assertEqual(condition["WFCondition"], 100)  # has any value
        self.assertIs(copy["WFLocalOnly"], True)
        self.assertEqual(condition["WFInput"]["Variable"], copy["WFInput"])
        self.assertEqual(copy["WFInput"]["Value"]["OutputUUID"], start["UUID"])

    def test_confirmation_receives_the_same_string_without_a_typing_prompt(self):
        _, _, copy, confirm, _, _ = self.params
        token = confirm["dictation"]
        self.assertEqual(token["WFSerializationType"], "WFTextTokenString")
        self.assertEqual(token["Value"]["string"], "\ufffc")
        self.assertEqual(token["Value"]["attachmentsByRange"], {"{0, 1}": copy["WFInput"]["Value"]})


if __name__ == "__main__":
    unittest.main()
