# Dictate with Siloquy

The app includes a signed, generic shortcut. Its six actions are Background Dictation, If the result has any value, Copy to Clipboard (Local Only), Confirm Dictation Copy, End If and Nothing. A failed copy prevents confirmation. Nothing suppresses the output preview. The shortcut has no embedded sample text, contact details or recording.

The unsigned source is in [generate.py](generate.py). After an intentional change, run these commands from ios. Signing sends the generic file to Apple for validation. There is no public iCloud link.

    python3 -B Shortcuts/test_workflow.py
    python3 Shortcuts/generate.py
    shortcuts sign --mode anyone --input "build/Unsigned/Dictate with Siloquy.shortcut" --output "build/Dictate with Siloquy.shortcut"

Check the preview in Shortcuts before replacing the bundled copy under Siloquy. If you change the bundle identifier or rename an intent, update the generator and re-sign. Existing imported shortcuts run independently of app updates.

In a disposable simulator, check that Confirm Dictation Copy has a blue Dictation variable. A blank parameter opens a keyboard on every stop. Verify denial keeps the recovery card, approval clears it, and the next invocation works without dismissing a Done dialog. Do not use personal text for these checks.
