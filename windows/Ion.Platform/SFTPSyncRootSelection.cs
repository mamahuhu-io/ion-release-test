namespace Ion.Platform;

public static class SFTPSyncRootSelection
{
    public static string Resolve(string current,IReadOnlyList<SFTPEntry> selected)
    {
        if(selected.Count==0)
        {
            if(current=="/")throw new InvalidOperationException(UILanguage.L("请进入远端子目录后同步。","Enter a remote subdirectory before synchronization."));
            return current;
        }
        if(selected.Count!=1||!selected[0].IsDirectory||selected[0].IsSymbolicLink)
            throw new InvalidOperationException(UILanguage.L("请只选择一个普通文件夹，或清除选择以同步当前目录。","Select one regular folder, or clear selection to synchronize the current directory."));
        return SFTPPath.Join(current,selected[0].Name);
    }
}
