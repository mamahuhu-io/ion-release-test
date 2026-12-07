using Ion.Platform;

static class SFTPBrowserStateChecks
{
    public static void Run()
    {
        int checks=0;void Check(bool ok,string label){if(!ok)throw new Exception(label);checks++;Console.WriteLine("PASS UX1a "+label);}
        static SFTPEntry File(string name,ulong size=1)=>new(name,size,null,0x8000);
        var state=new SFTPBrowserState();
        var files=new[]{File("beta.txt"),File(".hidden"),File("中文 空格.txt"),File("A.txt"),File("a.txt"),new SFTPEntry("folder",null,null,0x4000),File("line\nname"),File("line\\nname")};
        state.Commit(new("/first",files));
        Check(state.Visible.Length==8&&state.Visible[0].IsDirectory,"folders first and hidden files initially visible");
        state.SelectOnly(".hidden");state.ShowHidden=false;
        Check(state.Selected.Length==1&&state.HiddenSelectedCount==1&&state.EligibleCount==7,"hidden toggle preserves selected raw entry");
        state.Filter="TXT";state.SelectAllVisible();
        Check(state.Visible.Length==4&&state.Selected.Length==5&&state.HiddenSelectedCount==1,"Ctrl+A scope adds visible matching files without discarding hidden selection");
        state.SelectVisible(["A.txt"]);
        Check(state.Selected.Select(e=>e.Name).ToHashSet().SetEquals(["A.txt",".hidden"]),"native visible selection changes preserve hidden selection");
        state.Filter="中文 空";state.SelectAllVisible();
        Check(state.Visible.Length==1&&state.Selected.Length==3,"Unicode and spaces filter with selected item outside filter retained");
        state.Filter="does-not-exist";Check(state.Visible.Length==0&&state.EligibleCount>0,"empty search distinguished from empty directory");
        state.Filter="txt";state.Commit(new("/first",files.Where(e=>e.Name!="A.txt").ToArray()));
        Check(state.Filter=="txt"&&state.Selected.Length==2&&!state.IsSelected("A.txt"),"same-directory refresh retains filter and prunes removed selection");
        state.Commit(new("/second",[File(".hidden"),File("中文 空格.txt")]));
        Check(state.Selected.Length==0&&state.Filter==""&&!state.ShowHidden,"successful directory change clears selection/filter but retains hidden preference");
        state.Commit(new("/second",[File("line\nname"),File("line\\nname")]));state.SelectOnly("line\nname");
        Check(state.Selected.Single().Name=="line\nname"&&!state.IsSelected("line\\nname"),"escaped-looking names never alias raw identities");
        state.Commit(new("/case",[File("A"),File("a")]));state.SelectOnly("A");
        Check(state.Selected.Length==1&&state.Selected[0].Name=="A","selection preserves POSIX case distinctions");
        state.SelectVisible(["missing","a"]);Check(state.Selected is [{Name:"a"}],"selection rejects stale names outside current visible snapshot");
        state.ClearSelection();Check(state.Selected.Length==0&&state.HiddenSelectedCount==0,"clear removes visible and hidden selection");
        state.Commit(new("/empty",[]));Check(state.Visible.Length==0&&state.EligibleCount==0,"empty directory remains a distinct state");
        Console.WriteLine($"PASS UX1a {checks} browser model checks");
    }
}
