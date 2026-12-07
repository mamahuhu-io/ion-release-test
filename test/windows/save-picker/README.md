# Windows save-picker regression

Links the production `SFTPSavePicker.cs`. Requires Windows and .NET 10; use ARM64
and x64 processes independently. Production code does not reference this probe.

Publish: `dotnet publish -c Release -r win-arm64 --self-contained true -o <output>`.
Run `SavePickerProbe.exe` for native structure layout and invalid-name checks.

Interactive: `SavePickerProbe.exe save <absolute-target> <fresh-result-json>`.
Choose Save in the real native dialog. Repeat with a Unicode filename and an
existing disposable fixture file. Use `cancel` instead of `save` and choose Cancel.
The probe checks the selected path/cancellation and verifies that the picker
neither creates a new file nor changes an existing file. It does not transfer data.
Only use owned fixture paths; collision choices remain the transfer queue's job.
