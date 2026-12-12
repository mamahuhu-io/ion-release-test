// Use a fresh test directory; never read an installed user profile.
string root = Path.Combine(Path.GetTempPath(), "ion-language-checks-" + Guid.NewGuid().ToString("N"));
try
{
    LocalizationChecks.Run(root);
}
finally
{
    if (Directory.Exists(root)) Directory.Delete(root, true);
}
