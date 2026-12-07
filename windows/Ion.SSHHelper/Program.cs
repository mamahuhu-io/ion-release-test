using Ion.Platform.SSHBridge;
[assembly: System.Runtime.Versioning.SupportedOSPlatform("windows")]

// Dispatch before reading bridge context or authenticating. Explicit vault errors
// never fall back to an external host. Native stdio and argv remain inherited.
try
{
    var target=SSHBridgeCommand.ManagedTarget(args);
    bool redirected=Console.IsInputRedirected||Console.IsOutputRedirected||Console.IsErrorRedirected;
    if(target!=null && redirected)throw new ArgumentException("Explicit managed SSH requires an interactive console.");
    if(target==null && !redirected && Environment.GetEnvironmentVariable("ION_SSH_BRIDGE_PIPE")!=null)
    {
        var resolution=SSHExternalConfig.Resolve(args,Environment.GetEnvironmentVariable("ION_SSH_BRIDGE_TEST_HOME"),Environment.GetEnvironmentVariable("ION_SSH_BRIDGE_TEST_SYSTEM"));
        target=SSHBridgeCommand.AutomaticTarget(args,resolution);
        if(target!=null)Console.Error.WriteLine("[Ion] Managed SSH / shared SFTP (Ion host-key verification).");
        else if(args.Length>0 && args[0] is not ("-V" or "-G" or "-Q" or "-h"))Console.Error.WriteLine("[Ion] Native SSH / SFTP unavailable: "+resolution.NativeReason);
    }
    if(target==null)return await SSHBridgeCommand.Native(args,Environment.GetEnvironmentVariable("ION_SSH_NATIVE_PATH"));
    return await SSHBridgeHelper.Run(SSHBridgeEndpoint.FromEnvironment(),target);
}
catch(Exception ex)when(ex is IOException or InvalidDataException or ArgumentException or FormatException or OperationCanceledException or System.ComponentModel.Win32Exception or System.Text.Json.JsonException)
{Console.Error.WriteLine("Ion SSH bridge unavailable or connection cancelled.");return 125;}
