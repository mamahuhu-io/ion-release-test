using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Ion.Platform.UILanguage;

namespace Ion.App;

public partial class App
{
    readonly Dictionary<(SSHSession Session,string Remote),SFTPDirectorySyncWindow> synchronizationWindows=[];
    void ShowDirectorySync(SSHSession session,string remote)
    {
        if(!session.Running)return;
        var key=(session,remote);
        if(!synchronizationWindows.TryGetValue(key,out var sync))
        {
            sync=new(window,session,remote,transferRegistry.GetQueue(session,paths.Data),()=>ShowTransfers(session),()=>synchronizationWindows.Remove(key),SFTPHighlighter.ForData(paths.Data));
            synchronizationWindows.Add(key,sync);
        }
        sync.ApplyTheme(root,chromeBrushes);sync.Show();
    }
}
